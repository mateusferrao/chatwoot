# Turns a knowledge source into searchable chunks: extracts its text (Knowledge::Extractor), or
# reuses the text extracted before when only reindexing (reuse_text, after the account embedding
# model changed), splits it (Knowledge::Chunker), embeds the chunks (Knowledge::Embedder, the
# source title in front of each one as context) and replaces the chunks of the source at once.
#
# - Status: processing while it runs, then ready (with chunks_count, embedding_model and
#   processed_at) or failed (with a readable error_message). On a failure the previous chunks are
#   kept.
# - Errors are reported and end the job: no retry (Reprocess, in the Super Admin, runs it again).
# - A source deleted meanwhile ends the job silently. A source edited meanwhile (title, answer or
#   file), or whose account changed its embedding model meanwhile, gives way to the job the change
#   enqueued.
#
# Runs one at a time in the knowledge capsule of the agents worker (AutomatoAgents::KnowledgeCapsule),
# apart from the turns and the main Sidekiq. A deploy that stops the worker while an OCR runs (its
# shutdown timeout is 8 s) puts the job back on the queue, so it runs again and pays the OCR again;
# a killed worker loses it, and AutomatoAgents::ReconcileJob fails the source left processing.
class AutomatoAgents::Knowledge::IngestJob < ApplicationJob
  queue_as AutomatoAgents::KnowledgeCapsule::QUEUE

  INSERT_BATCH_SIZE = 500
  MAX_ERROR_MESSAGE_CHARS = 500

  def perform(source_id, reuse_text: false)
    @source = AutomatoAgents::KnowledgeSource.find_by(id: source_id)
    return if @source.nil?

    @input = @source.ingestion_input
    @source.update!(status: 'processing', error_message: nil)
    ingest(reuse_text)
  rescue ActiveRecord::RecordNotFound
    nil
  rescue StandardError => e
    fail_ingestion(e)
  end

  private

  def ingest(reuse_text)
    text = reuse_text && @source.extracted_text.present? ? @source.extracted_text : AutomatoAgents::Knowledge::Extractor.new(@source).text
    contents = AutomatoAgents::Knowledge::Chunker.new(text, spreadsheet: @source.spreadsheet?).chunks
    @model = AutomatoAgents::AccountSetting.for(@source.account).embedding_model
    vectors = AutomatoAgents::Knowledge::Embedder.new(team: @source.team, model: @model)
                                                 .embed(contents.map { |content| "#{@source.title}\n\n#{content}" })
    replace_chunks(text, contents, vectors)
  end

  # Locks the source, so two ingestions of it (a double Reprocess) never mix their chunks.
  def replace_chunks(text, contents, vectors)
    AutomatoAgents::KnowledgeSource.transaction do
      @source.lock!
      next unless current?

      AutomatoAgents::KnowledgeChunk.where(knowledge_source_id: @source.id).delete_all
      rows = chunk_rows(contents, vectors)
      # in bulk: a source has up to 2,000 chunks, written by this job only (no callbacks nor validations to run)
      rows.each_slice(INSERT_BATCH_SIZE) { |batch| AutomatoAgents::KnowledgeChunk.insert_all!(batch) } # rubocop:disable Rails/SkipsModelValidations
      @source.update!(status: 'ready', error_message: nil, extracted_text: text, chunks_count: rows.size,
                      embedding_model: @model, processed_at: Time.current)
    end
  end

  def chunk_rows(contents, vectors)
    contents.zip(vectors).each_with_index.map do |(content, vector), position|
      { account_id: @source.account_id, team_id: @source.team_id, knowledge_source_id: @source.id,
        position: position, content: content, embedding: vector, embedding_model: @model }
    end
  end

  # Not edited since this job started, and the account still embeds with the model of this job
  # once it picked one (an edit or a model change enqueued a newer job, whose result stands).
  def current?
    return false unless @source.ingestion_input == @input

    @model.nil? || AutomatoAgents::AccountSetting.for(@source.account).embedding_model == @model
  end

  def fail_ingestion(error)
    Rails.logger.error("[AutomatoAgents] knowledge ingestion failed source=#{@source&.id}: #{error.class}")
    ChatwootExceptionTracker.new(error, account: @source&.account).capture_exception
    return unless @source

    @source.reload
    @source.update!(status: 'failed', error_message: "#{error.class.name}: #{error.message}".first(MAX_ERROR_MESSAGE_CHARS)) if current?
  rescue ActiveRecord::RecordNotFound
    nil
  end
end
