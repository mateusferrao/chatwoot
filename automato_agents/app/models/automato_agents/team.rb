# == Schema Information
#
# Table name: automato_agents_teams
#
#  id                :bigint           not null, primary key
#  enabled           :boolean          default(FALSE), not null
#  name              :string           not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint           not null
#  active_version_id :bigint
#  agent_bot_id      :bigint
#
# Indexes
#
#  index_automato_agents_teams_on_account_id_and_name  (account_id,name) UNIQUE
#  index_automato_agents_teams_on_active_version_id    (active_version_id)
#  index_automato_agents_teams_on_agent_bot_id         (agent_bot_id)
#
class AutomatoAgents::Team < ApplicationRecord
  belongs_to :account
  belongs_to :agent_bot, optional: true
  has_many :team_inboxes, class_name: 'AutomatoAgents::TeamInbox', dependent: :destroy, inverse_of: :team
  has_many :inboxes, through: :team_inboxes
  has_many :agent_bot_inboxes, primary_key: :agent_bot_id, foreign_key: :agent_bot_id, inverse_of: false, dependent: nil
  # The runs are the audit trail of the agent (the foreign key would cascade them away): a team
  # that ran is disabled, not destroyed. Declared before the destroy callbacks so the check runs
  # first and nothing else happens.
  has_many :runs, class_name: 'AutomatoAgents::Run', dependent: :restrict_with_error, inverse_of: :team
  # Only a team that never ran gets here, so its playground sessions never had a turn.
  has_many :playground_sessions, class_name: 'AutomatoAgents::PlaygroundSession', dependent: :destroy, inverse_of: :team
  # Versions are immutable (readonly), so they go with a destroyed team in SQL; the foreign key
  # clears active_version_id as they go.
  has_many :agent_versions, class_name: 'AutomatoAgents::AgentVersion', dependent: :delete_all, inverse_of: :team
  # The knowledge base goes with a destroyed team (one that never ran, see runs above), its files
  # purged.
  has_many :knowledge_sources, class_name: 'AutomatoAgents::KnowledgeSource', dependent: :destroy, inverse_of: :team
  # The agent configuration the turns use; nil until the first version is saved (default agent).
  belongs_to :active_version, class_name: 'AutomatoAgents::AgentVersion', optional: true

  before_destroy :remove_agent_bot_links
  after_commit :provision, if: :saved_change_to_enabled?, on: [:create, :update]
  after_destroy_commit :hand_off_pending_conversations

  validates :name, presence: true, uniqueness: { scope: :account_id }
  validate :inboxes_belong_to_account
  validate :active_version_of_team
  # Checked before saving an active team, so it is never left enabled with its links inactive. A
  # disabled team is not checked: disabling must always work.
  # It is checked before the team has its bot (provisioned after commit), hence switched_on?.
  validate :inboxes_servable, if: -> { account.present? && switched_on? }

  def self.for_inbox(inbox)
    for_inbox_id(inbox.id)
  end

  def self.for_inbox_id(inbox_id)
    joins(:team_inboxes).find_by(team_inboxes: { inbox_id: inbox_id })
  end

  # The team and its account are enabled.
  def switched_on?
    enabled? && AutomatoAgents.enabled_for?(account)
  end

  # Switched on and with its bot: the bot can be deleted from the account settings, which
  # leaves the team without one until it is provisioned again.
  def active?
    agent_bot_id.present? && switched_on?
  end

  # The team answers this conversation now: the team is active, the conversation is pending
  # on the team's AgentBot and the agent is not paused there (a human replied). Callers
  # resolve the team from the conversation inbox.
  def serves?(conversation)
    conversation.pending? &&
      conversation.ai_assignee_type == 'AgentBot' &&
      conversation.assignee_agent_bot_id == agent_bot_id &&
      active? &&
      !AutomatoAgents::ConversationState.paused?(conversation)
  end

  # An inbox has a single bot link; the one of another bot is never taken over.
  def linked_to_another_bot?(inbox)
    other_bot_id = inbox.agent_bot_inbox&.agent_bot_id
    other_bot_id.present? && other_bot_id != agent_bot_id
  end

  # Why the team bot cannot serve its inboxes when active: an inbox linked to another bot, or
  # another bot provider (Dialogflow) answering it. Empty when it can.
  def serving_conflicts
    inboxes.filter_map do |inbox|
      if linked_to_another_bot?(inbox)
        I18n.t('automato_agents.errors.inbox_linked_to_another_bot', inbox: inbox.name)
      elsif (provider = inbox.conflicting_bot_provider(:agent_bot))
        "#{inbox.name}: #{I18n.t('errors.inboxes.bot_provider_conflict', current_provider: provider, requested_provider: 'Agent Bot')}"
      end
    end
  end

  # The agents a handoff rule may send conversations to, as ActionService#assign_agent accepts
  # them: confirmed users of the account who are members of one of the team inboxes, or its
  # administrators.
  def handoff_agents
    users = account.users.where.not(confirmed_at: nil)
    members = InboxMember.where(inbox_id: team_inboxes.select(:inbox_id)).select(:user_id)
    users.where(id: members).or(users.where(account_users: { role: :administrator }))
  end

  def pending_bot_conversations
    Conversation.pending.where(account_id: account_id, ai_assignee_type: 'AgentBot', assignee_agent_bot_id: agent_bot_id)
  end

  private

  def provision
    AutomatoAgents::Teams::ProvisionService.new(self).perform
  end

  def remove_agent_bot_links
    agent_bot_inboxes.destroy_all
  end

  # Customers waiting on the bot of a destroyed team go to humans now, not on their next message.
  def hand_off_pending_conversations
    return if agent_bot_id.blank?

    pending_bot_conversations.find_each(&:bot_handoff!)
  end

  def inboxes_belong_to_account
    return if inboxes.all? { |inbox| inbox.account_id == account_id }

    errors.add(:inboxes, :other_account)
  end

  def active_version_of_team
    return if active_version.nil? || active_version.team_id == id

    errors.add(:active_version, :other_team)
  end

  def inboxes_servable
    serving_conflicts.each { |conflict| errors.add(:base, conflict) }
  end
end
