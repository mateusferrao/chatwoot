# Turns texts into embedding vectors with the account embedding model, through OpenRouter, in
# batches of BATCH_SIZE texts a call. Each call goes to the ledger (kind embedding), with the
# team, at the cost OpenRouter reports; the embedding of a turn's knowledge search
# (AutomatoAgents::Knowledge::Search) also carries the run and its conversation, which tells it
# apart from the ingestion.
class AutomatoAgents::Knowledge::Embedder
  BATCH_SIZE = 64
  # The size of AutomatoAgents::KnowledgeChunk#embedding (vector(1536)).
  DIMENSIONS = 1536

  class UnexpectedResponseError < StandardError
  end

  # The ledger entries of the calls made so far.
  attr_reader :usage_entries

  # run: the turn the embeddings are for, if any.
  def initialize(team:, model:, llm_context: nil, run: nil)
    @team = team
    @model = model
    @llm_context = llm_context
    @run = run
    @usage_entries = []
  end

  # Returns one vector per text, in order.
  def embed(texts)
    texts.each_slice(BATCH_SIZE).flat_map { |batch| embed_batch(batch) }
  end

  private

  def embed_batch(batch)
    embedding = llm_context.embed(batch, model: @model, provider: AutomatoAgents::Llm::OpenRouterProvider::PROVIDER,
                                         assume_model_exists: true, dimensions: DIMENSIONS)
    @usage_entries << AutomatoAgents::Usage::Recorder.record!(account: @team.account, model: @model, message: embedding, kind: 'embedding',
                                                              team: @team, run: @run, conversation: @run&.conversation)
    vectors = embedding.vectors
    unless vectors.size == batch.size && vectors.all? { |vector| vector.size == DIMENSIONS }
      raise UnexpectedResponseError, "expected #{batch.size} vectors of #{DIMENSIONS} dimensions from #{@model}"
    end

    vectors
  end

  def llm_context
    @llm_context ||= AutomatoAgents::Llm::OpenRouterProvider.new(account: @team.account).embedding_context
  end
end
