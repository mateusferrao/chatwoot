# Turns texts into embedding vectors with the account embedding model, through OpenRouter, in
# batches of BATCH_SIZE texts a call. Each call goes to the ledger (kind embedding), with the
# team, at the cost OpenRouter reports.
class AutomatoAgents::Knowledge::Embedder
  BATCH_SIZE = 64
  # The size of AutomatoAgents::KnowledgeChunk#embedding (vector(1536)).
  DIMENSIONS = 1536

  class UnexpectedResponseError < StandardError
  end

  def initialize(team:, model:, llm_context: nil)
    @team = team
    @model = model
    @llm_context = llm_context
  end

  # Returns one vector per text, in order.
  def embed(texts)
    texts.each_slice(BATCH_SIZE).flat_map { |batch| embed_batch(batch) }
  end

  private

  def embed_batch(batch)
    embedding = llm_context.embed(batch, model: @model, provider: AutomatoAgents::Llm::OpenRouterProvider::PROVIDER,
                                         assume_model_exists: true, dimensions: DIMENSIONS)
    AutomatoAgents::Usage::Recorder.record!(account: @team.account, model: @model, message: embedding, kind: 'embedding', team: @team)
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
