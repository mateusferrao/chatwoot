# == Schema Information
#
# Table name: automato_agents_knowledge_sources
#
#  id              :bigint           not null, primary key
#  answer          :text
#  chunks_count    :integer          default(0), not null
#  embedding_model :string
#  error_message   :text
#  extracted_text  :text
#  kind            :string           not null
#  processed_at    :datetime
#  status          :string           default("pending"), not null
#  title           :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint           not null
#  team_id         :bigint           not null
#
# Indexes
#
#  index_automato_agents_knowledge_sources_on_account_id  (account_id)
#  index_automato_agents_knowledge_sources_on_team_id     (team_id)
#
# A source of the knowledge base of a team: a file (PDF, DOCX, XLSX, TXT or CSV, in Active
# Storage) or a typed FAQ (title is the question). AutomatoAgents::Knowledge::IngestJob turns it
# into searchable chunks (AutomatoAgents::KnowledgeChunk); status tells where it is.
class AutomatoAgents::KnowledgeSource < ApplicationRecord
  KINDS = %w[file faq].freeze
  STATUSES = %w[pending processing ready failed].freeze

  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team', inverse_of: :knowledge_sources
  has_many :chunks, class_name: 'AutomatoAgents::KnowledgeChunk', dependent: :delete_all, inverse_of: :knowledge_source

  before_validation :assign_account_from_team
  before_save :mark_pending, if: :ingestion_input_changed?
  # Declared before has_one_attached: after_commit callbacks run in reverse order of declaration
  # (config.load_defaults 7.0), so the file is uploaded before the job is enqueued.
  after_commit :enqueue_ingestion, on: [:create, :update], if: -> { @ingestion_requested }

  has_one_attached :file

  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :title, presence: true
  # FAQ answers keep the 20,000 characters ApplicationRecord gives every text column; a longer
  # text belongs in a file.
  validates :answer, presence: true, if: :faq?
  # Its own length validator lifts the 20,000 characters ApplicationRecord gives text columns.
  validates :extracted_text, length: { maximum: AutomatoAgents::Knowledge::Extractor::MAX_SOURCE_CHARS }
  validate :no_file_in_faq, if: :faq?
  validate :team_of_account
  # Checked when the file is given, so lowering the account limit later does not invalidate the
  # sources already ingested.
  validate :supported_file, if: -> { file? && (new_record? || attachment_changes.key?('file')) }

  def faq?
    kind == 'faq'
  end

  def file?
    kind == 'file'
  end

  # The document kind of the file (:pdf, :docx, :xlsx or :text), nil when it is not supported.
  def file_kind
    return unless file.attached?

    content_type = file.content_type.to_s.split(';').first.to_s.strip.downcase
    extension = File.extname(file.filename.to_s).delete_prefix('.').downcase
    AutomatoAgents::Media::Kind.document_kind(content_type, extension)
  end

  def spreadsheet?
    file? && file_kind == :xlsx
  end

  # What the chunks are made of: an ingestion that finds it changed gives way to the one the
  # change enqueued (see AutomatoAgents::Knowledge::IngestJob).
  def ingestion_input
    [title, answer, file.attachment&.blob_id]
  end

  # Ingests again, extracting the text again (Super Admin "Reprocess").
  def reprocess!
    update!(status: 'pending')
    AutomatoAgents::Knowledge::IngestJob.perform_later(id)
  end

  private

  def assign_account_from_team
    self.account_id ||= team&.account_id
  end

  def ingestion_input_changed?
    new_record? || will_save_change_to_title? || will_save_change_to_answer? || attachment_changes.key?('file')
  end

  def mark_pending
    self.status = 'pending'
    @ingestion_requested = true
  end

  def enqueue_ingestion
    @ingestion_requested = false
    AutomatoAgents::Knowledge::IngestJob.perform_later(id)
  end

  def team_of_account
    return if team.nil? || team.account_id == account_id

    errors.add(:team, :other_account)
  end

  def no_file_in_faq
    errors.add(:file, :not_allowed_in_faq) if file.attached?
  end

  def supported_file
    return errors.add(:file, :blank) unless file.attached?
    return errors.add(:file, :unsupported_type) if file_kind.nil?

    return if account.nil?

    max_mb = AutomatoAgents::AccountSetting.for(account).knowledge_max_file_mb
    errors.add(:file, :too_large, max_mb: max_mb) if file.blob.byte_size > max_mb.megabytes
  end
end
