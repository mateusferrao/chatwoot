# A message of a playground session (AutomatoAgents::PlaygroundSession): typed by the Super Admin
# as the customer, with its attachments, or written by the agent in a turn (run). The media port
# reads a customer message as it reads a message of the core (content and attachments).
class AutomatoAgents::PlaygroundMessage < ApplicationRecord
  ROLES = %w[customer agent].freeze
  # A turn converts at most this many attachments, so a message never needs more.
  MAX_ATTACHMENTS = AutomatoAgents::Media::TurnInput::MAX_ATTACHMENTS_PER_TURN

  belongs_to :playground_session, class_name: 'AutomatoAgents::PlaygroundSession', inverse_of: :messages
  # the turn that wrote an agent message
  belongs_to :run, class_name: 'AutomatoAgents::Run', optional: true
  # autosave: the errors of an attachment (e.g. a file over the account limit) are the message's
  has_many :attachments, -> { order(:id) }, class_name: 'AutomatoAgents::PlaygroundAttachment', dependent: :destroy, inverse_of: :message,
                                            autosave: true

  validates :role, inclusion: { in: ROLES }
  validate :customer_message_not_empty
  validate :attachments_within_limit

  def customer?
    role == 'customer'
  end

  # The media port tells the dashboard about a transcribed audio through the core message
  # (Media::Converter). The playground page reloads itself while a turn runs, so nothing to tell.
  def send_update_event; end

  private

  def customer_message_not_empty
    return unless customer? && content.blank? && attachments.empty?

    errors.add(:base, :empty)
  end

  def attachments_within_limit
    errors.add(:base, :too_many_attachments, count: MAX_ATTACHMENTS) if attachments.size > MAX_ATTACHMENTS
  end
end
