# A test conversation with the agent of a team, opened in the Super Admin: the customer messages
# are typed there, and the agent of the chosen version answers them in turns of their own
# (AutomatoAgents::Playground::Turn), recorded as runs like the real ones. Nothing of it is created
# in the account CRM (no inbox, contact, conversation nor message of the core), and nothing is
# sent to WhatsApp. A handoff is only simulated: the session records the rule and takes no more
# messages. Sessions are not destroyed, so their trail stays. The progress of the form procedure of
# the version is kept in procedure_state, as a conversation keeps it in its ConversationState.
class AutomatoAgents::PlaygroundSession < ApplicationRecord
  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team', inverse_of: :playground_sessions
  # nil: the default agent of a team without versions
  belongs_to :agent_version, class_name: 'AutomatoAgents::AgentVersion', optional: true
  # the Super Admin who opened it
  belongs_to :author, class_name: 'User', optional: true
  has_many :messages, -> { order(:id) }, class_name: 'AutomatoAgents::PlaygroundMessage', dependent: :destroy, inverse_of: :playground_session
  has_many :runs, class_name: 'AutomatoAgents::Run', dependent: :destroy, inverse_of: :playground_session

  validate :agent_version_of_team

  before_validation :assign_account, on: :create

  # The customer messages not answered by a turn yet, oldest first: those after the last one a
  # turn took (Run#trigger_message_id), whether it answered, failed or was abandoned.
  def unanswered_customer_messages
    answered_through = runs.maximum(:trigger_message_id)
    unanswered = messages.where(role: 'customer')
    answered_through ? unanswered.where(id: (answered_through + 1)..) : unanswered
  end

  # A turn is running, or is still to run for the last customer messages.
  def awaiting_reply?
    runs.exists?(status: 'running') || unanswered_customer_messages.exists?
  end

  def handed_off?
    handed_off_rule.present?
  end

  # The customer may write while the agent is not answering and the conversation was not handed off.
  def accepts_messages?
    !handed_off? && !awaiting_reply?
  end

  def total_cost_usd
    runs.sum(:cost_usd)
  end

  private

  def assign_account
    self.account_id = team&.account_id
  end

  def agent_version_of_team
    return if agent_version.nil? || agent_version.team_id == team_id

    errors.add(:agent_version, :other_team)
  end
end
