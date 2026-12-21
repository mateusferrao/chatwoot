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
    texts.each_slice(BATCH_SIZE).flat_map { |batch| accept(request(batch), batch.size) }
  end

  # The provider call for one batch of at most BATCH_SIZE texts, alone, so a caller can tell its
  # failures from the ledger's (AutomatoAgents::Knowledge::Search).
  def request(batch)
    llm_context.embed(batch, model: @model, provider: AutomatoAgents::Llm::OpenRouterProvider::PROVIDER,
                             assume_model_exists: true, dimensions: DIMENSIONS)
  end

  # Records the call of a batch of size texts in the ledger and returns its vectors, checked.
  def accept(embedding, size)
    @usage_entries << AutomatoAgents::Usage::Recorder.record!(account: @team.account, model: @model, message: embedding, kind: 'embedding',
                                                              team: @team, run: @run, conversation: @run&.conversation)
    vectors = embedding.vectors
    unless vectors.is_a?(Array) && vectors.size == size && vectors.all? { |vector| vector.is_a?(Array) && vector.size == DIMENSIONS }
      raise UnexpectedResponseError, "expected #{size} vectors of #{DIMENSIONS} dimensions from #{@model}"
    end

    vectors
  end

  private

  def llm_context
    @llm_context ||= AutomatoAgents::Llm::OpenRouterProvider.new(account: @team.account).embedding_context
  end
end
