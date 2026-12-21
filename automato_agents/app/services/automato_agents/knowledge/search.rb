# The knowledge base search of a turn: the chunks of the team base relevant to the customer text,
# which AutomatoAgents::Agents::Builder puts in the agent instructions. A hybrid search:
# - by meaning: the CANDIDATES chunks nearest to the embedding of the text (cosine distance, HNSW
#   index), among those embedded with the account embedding model, dropping the ones below the
#   account knowledge_min_similarity;
# - by words: the CANDIDATES chunks with the best ts_rank for the words of the text
#   (AutomatoAgents::KnowledgeChunk.matching_text, full-text GIN index);
# fused by reciprocal rank (score = sum of 1 / (RRF_K + rank) over both lists), keeping the account
# knowledge_top_k best.
#
# A team without chunks (or a turn without words to search) is not searched, so it pays no
# embedding. The chunks of a source being reprocessed, or whose reprocessing failed, are kept and
# searched. The embedding of the text goes to the ledger (kind embedding, with the run and its
# conversation). When the provider call fails in any way, only the words are searched and the error
# is kept in the step; a database failure (the ledger, the queries) reaches the turn failure path.
# Every search is recorded as a knowledge_search step.
class AutomatoAgents::Knowledge::Search
  CANDIDATES = 20
  RRF_K = 60
  MAX_QUERY_CHARS = 2_000
  # A shorter text ("e quanto custa?") is searched after the previous customer message.
  SHORT_QUERY_CHARS = 40
  ERROR_MESSAGE_CHARS = 500

  # A chunk found, with its cosine similarity (nil when not found by meaning), its ts_rank (nil
  # when not found by words) and its fused score.
  Hit = Struct.new(:knowledge_chunk, :similarity, :fts_rank, :score)

  def initialize(run:, setting:)
    @run = run
    @setting = setting
  end

  # The chunks for the customer's words, best first, each with its source loaded. previous_text:
  # the words of the previous customer message, the context of a short text.
  def chunks_for(text, previous_text: nil)
    started_at = Time.current
    query = query_for(text, previous_text)
    return [] if query.empty? || !AutomatoAgents::KnowledgeChunk.exists?(team_id: @run.team_id)

    by_meaning = nearest_chunks(query)
    by_words = team_chunks.matching_text(query).limit(CANDIDATES).to_a
    hits = fuse(by_meaning, by_words)
    record(query, hits, { vector: by_meaning.size, full_text: by_words.size }, started_at)
    hits.map(&:knowledge_chunk)
  end

  private

  # The end of a long text is kept: a question after a long paste or attachment survives.
  def query_for(text, previous_text)
    query = text.to_s.squish
    previous = previous_text.to_s.squish
    query = "#{previous} #{query}".strip if query.length < SHORT_QUERY_CHARS && previous.present?
    query.last(MAX_QUERY_CHARS)
  end

  def team_chunks
    AutomatoAgents::KnowledgeChunk.where(team_id: @run.team_id).preload(:knowledge_source)
  end

  # [chunk, similarity] pairs, the nearest first; [] when the embedding fails. Sorted again here:
  # with hnsw.iterative_scan = relaxed_order (a deploy requirement, see the README), the index may
  # return near ties out of order.
  def nearest_chunks(query)
    vector = embed(query)
    return [] if vector.nil?

    team_chunks.where(embedding_model: @setting.embedding_model)
               .nearest_neighbors(:embedding, vector, distance: 'cosine').limit(CANDIDATES).to_a
               .map { |chunk| [chunk, 1 - chunk.neighbor_distance] }
               .select { |_chunk, similarity| similarity >= @setting.knowledge_min_similarity }
               .sort_by { |chunk, similarity| [-similarity, chunk.id] }
  end

  # Only the provider call and the check of its answer fall back to the words: RubyLLM raises
  # anything from network errors to a NoMethodError on a 200 with an error body. Recording the
  # call in the ledger is a database write, and fails the turn.
  def embed(query)
    @embedder = AutomatoAgents::Knowledge::Embedder.new(
      team: @run.team, model: @setting.embedding_model, run: @run,
      llm_context: AutomatoAgents::Llm::OpenRouterProvider.new(account: @run.account).query_embedding_context
    )
    embedding = requested_embedding(query)
    accepted_vector(embedding) if embedding
  end

  def requested_embedding(query)
    @embedder.request([query])
  rescue StandardError => e
    embedding_failed(e)
  end

  def accepted_vector(embedding)
    @embedder.accept(embedding, 1).first
  rescue AutomatoAgents::Knowledge::Embedder::UnexpectedResponseError => e
    embedding_failed(e)
  end

  def embedding_failed(error)
    Rails.logger.warn("[AutomatoAgents] knowledge query embedding failed run=#{@run.id}: #{error.class}; searching by words only")
    ChatwootExceptionTracker.new(error, account: @run.account).capture_exception
    @embedding_error = "#{error.class}: #{error.message}".first(ERROR_MESSAGE_CHARS)
    nil
  end

  def fuse(by_meaning, by_words)
    hits = {}
    by_meaning.each_with_index do |(chunk, similarity), index|
      hit_for(hits, chunk, index).similarity = similarity
    end
    by_words.each_with_index do |chunk, index|
      hit_for(hits, chunk, index).fts_rank = chunk.fts_rank
    end
    hits.values.sort_by { |hit| [-hit.score, -hit.similarity.to_f, hit.knowledge_chunk.id] }.first(@setting.knowledge_top_k)
  end

  # The hit of chunk, adding the reciprocal rank of its position (index) in one of the lists.
  def hit_for(hits, chunk, index)
    hit = hits[chunk.id] ||= Hit.new(chunk, nil, nil, 0.0)
    hit.score += 1.0 / (RRF_K + index + 1)
    hit
  end

  def record(query, hits, candidates, started_at)
    @run.add_step!(
      kind: 'knowledge_search',
      name: @embedding_error ? 'full_text' : 'hybrid',
      input: { query: query, candidates: candidates },
      output: { chunks: hits.each_with_index.map { |hit, index| trace(hit, index + 1) }, embedding_error: @embedding_error }.compact,
      cost_usd: @embedder.usage_entries.first&.cost_usd,
      duration_ms: ((Time.current - started_at) * 1000).round
    )
  end

  def trace(hit, rank)
    chunk = hit.knowledge_chunk
    {
      rank: rank, chunk_id: chunk.id, source_id: chunk.knowledge_source_id, source_title: chunk.knowledge_source.title,
      position: chunk.position, score: hit.score, similarity: hit.similarity, fts_rank: hit.fts_rank
    }
  end
end
