# Reindexes the knowledge base of an account after its embedding model changed
# (AutomatoAgents::AccountSetting): every source goes back to pending and is enqueued, in batches,
# to be embedded again with the new model from the text extracted before (no OCR paid again).
#
# Runs in the knowledge capsule, like the ingestions it enqueues (AutomatoAgents::KnowledgeCapsule).
class AutomatoAgents::Knowledge::ReindexJob < ApplicationJob
  queue_as AutomatoAgents::KnowledgeCapsule::QUEUE

  BATCH_SIZE = 100

  def perform(account_id)
    AutomatoAgents::KnowledgeSource.where(account_id: account_id).in_batches(of: BATCH_SIZE) do |sources|
      ids = sources.ids
      # the status only, by id: loading the sources would load their extracted texts (up to 1M characters each)
      sources.update_all(status: 'pending', updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
      ActiveJob.perform_all_later(ids.map { |id| AutomatoAgents::Knowledge::IngestJob.new(id, reuse_text: true) })
    end
  end
end
