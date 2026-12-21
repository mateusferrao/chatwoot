# Reindexes the knowledge base of an account after its embedding model changed
# (AutomatoAgents::AccountSetting): every source goes back to pending and is enqueued, in batches,
# to be embedded again with the new model from the text extracted before (no OCR paid again).
class AutomatoAgents::Knowledge::ReindexJob < ApplicationJob
  queue_as :automato_agents

  BATCH_SIZE = 100

  def perform(account_id)
    AutomatoAgents::KnowledgeSource.where(account_id: account_id).in_batches(of: BATCH_SIZE) do |sources|
      sources.each { |source| source.update!(status: 'pending') }
      ActiveJob.perform_all_later(sources.map { |source| AutomatoAgents::Knowledge::IngestJob.new(source.id, reuse_text: true) })
    end
  end
end
