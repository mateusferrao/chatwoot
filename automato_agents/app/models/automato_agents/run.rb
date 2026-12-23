# One agent turn: of a conversation served by a team (AutomatoAgents::Turn), or of a playground
# session in the Super Admin (AutomatoAgents::Playground::Turn). Exactly one of the two.
class AutomatoAgents::Run < ApplicationRecord
  STATUSES = %w[running succeeded failed].freeze

  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team'
  belongs_to :conversation, optional: true
  belongs_to :playground_session, class_name: 'AutomatoAgents::PlaygroundSession', optional: true, inverse_of: :runs
  has_many :steps, -> { order(:position) }, class_name: 'AutomatoAgents::Step', dependent: :destroy, inverse_of: :run
  has_many :usage_entries, class_name: 'AutomatoAgents::UsageEntry', dependent: :nullify, inverse_of: :run

  validates :status, inclusion: { in: STATUSES }
  validate :conversation_or_playground_session

  # The actions the agent did in the earlier runs of the conversation (or playground session),
  # read once for the run: its instructions and each of its tool calls use them.
  def done_actions
    @done_actions ||= AutomatoAgents::Tools::DoneActions.new(self)
  end

  def add_step!(kind:, **attributes)
    steps.create!(position: steps.maximum(:position).to_i + 1, kind: kind, **attributes)
  end

  # Whether the team still answers the conversation of this run (not of the playground), read
  # fresh: Team#serves? sees a human reply once its event paused the agent. Until that event is
  # processed, a human reply after the last customer message of the run already means a person
  # is answering (that event then hands the conversation off). Checked before sending the answer
  # (AutomatoAgents::Turn) and before each action (AutomatoAgents::Tools::Base).
  def still_served?
    conversation.reload
    team.reload.serves?(conversation) &&
      !AutomatoAgents::Chatwoot::HumanReply.of(conversation.messages).exists?(id: (trigger_message_id + 1)..)
  end

  private

  def conversation_or_playground_session
    return if conversation_id.present? ^ playground_session_id.present?

    errors.add(:base, :conversation_or_playground_session)
  end
end
