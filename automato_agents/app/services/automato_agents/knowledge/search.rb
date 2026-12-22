# The knowledge base search of a turn: the chunks of the team base relevant to the customer text,
# which AutomatoAgents::Agents::Builder puts in the agent instructions. A hybrid search:
# - by meaning: the CANDIDATES chunks nearest to the embedding of the text (cosine distance, HNSW
#   index), among those embedded with the account embedding model, dropping the ones below the
#   account knowledge_min_similarity;
# - by words: the CANDIDATES chunks with the best ts_rank for the words of the text
#   (AutomatoAgents::KnowledgeChunk.matching_text, full-text GIN index);
# fused by reciprocal rank (score = sum of 1 / (RRF_K + rank) over the lists), keeping the account
# knowledge_top_k best.
#
# What the customer said is searched with its context too: by meaning both alone and after the
# context, by words alone. The context gives the meaning of a follow-up, but alone it would pull the
# search back to the previous subject ("e quais categorias?" after a question about refunds), so the
# text itself keeps two of the three lists. The context is the material the customer sent with it
# (a document, an image), or for a short text ("e quanto custa?") the previous customer message.
# Searched alone, a long attachment would drown the question asked about it; material sent without
# a word is searched by itself.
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
  # A shorter text ("e quanto custa?") is also searched after the previous customer message.
  SHORT_QUERY_CHARS = 40
  ERROR_MESSAGE_CHARS = 500

  # A chunk found, with its cosine similarity (nil when not found by meaning), its ts_rank (nil
  # when not found by words) and its fused score.
  Hit = Struct.new(:knowledge_chunk, :similarity, :fts_rank, :score)

  def initialize(run:, setting:)
    @run = run
    @setting = setting
  end

  # The chunks for what the customer said, best first, each with its source loaded. material: the
  # text of what they sent with it. previous_text: the previous customer message, the context of a
  # short text.
  def chunks_for(text, material: nil, previous_text: nil)
    started_at = Time.current
    queries = queries_for(text, material.to_s.squish, previous_text.to_s.squish)
    return [] if queries.empty? || !AutomatoAgents::KnowledgeChunk.exists?(team_id: @run.team_id)

    by_meaning = nearest_chunks(queries)
    by_words = team_chunks.matching_text(queries.first).limit(CANDIDATES).to_a
    hits = fuse(by_meaning, by_words)
    record(queries, hits, { vector: by_meaning.sum(&:size), full_text: by_words.size }, started_at)
    hits.map(&:knowledge_chunk)
  end

  private

  # The text, and the text after its context (searched by meaning only). A turn without words is
  # searched with its material, or without either (a sticker) with the previous message. The end
  # of a long query is kept: a question after a long paste or attachment survives.
  def queries_for(text, material, previous)
    query = text.to_s.squish
    queries = if query.empty?
                [material.presence || previous]
              elsif material.present?
                [query, "#{material} #{query}"]
              elsif query.length < SHORT_QUERY_CHARS && previous.present?
                [query, "#{previous} #{query}"]
              else
                [query]
              end
    queries.compact_blank.map { |each_query| each_query.last(MAX_QUERY_CHARS) }
  end

  def team_chunks
    AutomatoAgents::KnowledgeChunk.where(team_id: @run.team_id).preload(:knowledge_source)
  end

  # One list per query of [chunk, similarity] pairs, the nearest first; [] when the embedding fails.
  def nearest_chunks(queries)
    vectors = embed(queries)
    return [] if vectors.nil?

    vectors.map { |vector| nearest_to(vector) }
  end

  # Sorted again here: with hnsw.iterative_scan = relaxed_order (a deploy requirement, see the
  # README), the index may return near ties out of order.
  def nearest_to(vector)
    team_chunks.where(embedding_model: @setting.embedding_model)
               .nearest_neighbors(:embedding, vector, distance: 'cosine').limit(CANDIDATES).to_a
               .map { |chunk| [chunk, 1 - chunk.neighbor_distance] }
               .select { |_chunk, similarity| similarity >= @setting.knowledge_min_similarity }
               .sort_by { |chunk, similarity| [-similarity, chunk.id] }
  end

  # Only the provider call and the check of its answer fall back to the words: RubyLLM raises
  # anything from network errors to a NoMethodError on a 200 with an error body. Recording the
  # call in the ledger is a database write, and fails the turn.
  def embed(queries)
    @embedder = AutomatoAgents::Knowledge::Embedder.new(
      team: @run.team, model: @setting.embedding_model, run: @run,
      llm_context: AutomatoAgents::Llm::OpenRouterProvider.new(account: @run.account).query_embedding_context
    )
    embedding = requested_embedding(queries)
    accepted_vectors(embedding, queries.size) if embedding
  end

  def requested_embedding(queries)
    @embedder.request(queries)
  rescue StandardError => e
    embedding_failed(e)
  end

  def accepted_vectors(embedding, size)
    @embedder.accept(embedding, size)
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
    by_meaning.each do |nearest|
      nearest.each_with_index do |(chunk, similarity), index|
        hit = hit_for(hits, chunk, index)
        hit.similarity = [hit.similarity, similarity].compact.max
      end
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

  def record(queries, hits, candidates, started_at)
    @run.add_step!(
      kind: 'knowledge_search',
      name: @embedding_error ? 'full_text' : 'hybrid',
      input: { query: queries.first, context_query: queries.second, candidates: candidates }.compact,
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
