# == Schema Information
#
# Table name: automato_agents_agent_versions
#
#  id                 :bigint           not null, primary key
#  display_name       :string           not null
#  draft              :boolean          default(FALSE), not null
#  greeting           :text
#  handoff_rules      :jsonb            not null
#  instructions       :text
#  max_response_chars :integer
#  model              :string
#  note               :text
#  number             :integer          not null
#  persona            :text
#  procedures         :jsonb            not null
#  tone               :text
#  tools              :jsonb            not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  account_id         :bigint           not null
#  author_id          :bigint
#  team_id            :bigint           not null
#
# Indexes
#
#  index_automato_agents_agent_versions_on_account_id           (account_id)
#  index_automato_agents_agent_versions_on_team_id_and_number  (team_id,number) UNIQUE
#
# The agent configuration of a team, saved from the Super Admin. Every save creates a new
# immutable version, numbered per team, and makes it the team's active version (in the same
# transaction), unless it is saved as a draft, to be tried in the playground first. Restoring an
# older version (or a draft) creates a new one with its content and activates it, so the history
# stays linear.
class AutomatoAgents::AgentVersion < ApplicationRecord
  # What a version configures; restoring copies these.
  CONTENT_ATTRIBUTES = %w[display_name persona tone instructions greeting max_response_chars model handoff_rules tools procedures].freeze

  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team', inverse_of: :agent_versions
  # the Super Admin who saved it (nil when saved from the console)
  belongs_to :author, class_name: 'User', optional: true

  validates :display_name, presence: true, length: { maximum: 255 }
  validates :model, length: { maximum: 255 }
  # blank: no limit
  validates :max_response_chars, numericality: { only_integer: true, greater_than_or_equal_to: 50, less_than_or_equal_to: 4000 }, allow_nil: true
  # Wrapped under their names: the core validator names each error after its JSON path, which then
  # starts with handoff_rules or tools (it has no name for the root of the validated hash).
  validates_with JsonSchemaValidator,
                 schema: {
                   'type' => 'object',
                   'properties' => { 'handoff_rules' => AutomatoAgents::HandoffRules::SCHEMA, 'tools' => AutomatoAgents::AgentTools::SCHEMA }
                 },
                 attribute_resolver: ->(version) { version.slice(:handoff_rules, :tools) }
  validate :handoff_rules_complete, if: -> { AutomatoAgents::HandoffRules.valid_shape?(handoff_rules) }
  validate :tools_of_account, if: -> { AutomatoAgents::AgentTools.valid_shape?(tools) }
  # Typed as JSON in the Super Admin: its own messages, clearer than the core validator's.
  validate :procedures_valid

  before_validation :assign_account, on: :create
  before_create :assign_number
  after_create :activate, unless: :draft?

  def readonly?
    persisted? || super
  end

  def active?
    team.active_version_id == id
  end

  def handoff
    AutomatoAgents::HandoffRules.new(handoff_rules)
  end

  def agent_tools
    AutomatoAgents::AgentTools.new(tools)
  end

  # Whether a handoff destination (HandoffRules::DESTINATION_SCHEMA) is a team of the account of the
  # version, or an agent the handoff can assign (Team#handoff_agents); none always is. Without a
  # team the version has no account, and the team is already required.
  def handoff_destination_assignable?(destination)
    return true if destination['type'] == 'none' || account.nil?

    destinations = destination['type'] == 'team' ? account.teams : team.handoff_agents
    destination['id'].present? && destinations.exists?(id: destination['id'])
  end

  def restore!(author:)
    self.class.create!(
      team: team,
      author: author,
      note: I18n.t('automato_agents.agent_versions.restored_note', number: number),
      **attributes.slice(*CONTENT_ATTRIBUTES)
    )
  end

  private

  # A rule that is on needs its message (and the sensitive topics rule, its topics). Destinations
  # are checked on or off: a team of the version account, or an agent the handoff can assign
  # (Team#handoff_agents), so no destination that never applies is stored.
  def handoff_rules_complete
    rules = handoff
    handoff_rules.each_key do |rule|
      rule_name = I18n.t("automato_agents.handoff.rules.#{rule}")
      validate_enabled_handoff_rule(rules, rule, rule_name) if rules.enabled?(rule)
      validate_handoff_destination(rules.destination(rule), rule_name)
    end
  end

  def validate_enabled_handoff_rule(rules, rule, rule_name)
    errors.add(:handoff_rules, :message_blank, rule: rule_name) if rules.message(rule).strip.empty?
    errors.add(:handoff_rules, :topics_blank, rule: rule_name) if rule == 'sensitive_topics' && rules.topics.none?(&:present?)
  end

  def validate_handoff_destination(destination, rule_name)
    return if handoff_destination_assignable?(destination)

    errors.add(:handoff_rules, :"#{destination['type']}_destination_not_assignable", rule: rule_name)
  end

  # The values each tool may apply (AutomatoAgents::AgentToolsValidator).
  def tools_of_account
    AutomatoAgents::AgentToolsValidator.validate(self)
  end

  # The shape and the account values of the form procedures (AutomatoAgents::ProceduresValidator).
  def procedures_valid
    AutomatoAgents::ProceduresValidator.validate(self)
  end

  def assign_account
    self.account_id = team&.account_id
  end

  # The team row lock serializes concurrent saves of the same team, so each one sees the
  # number the previous one took (the unique index is the last line of defense).
  def assign_number
    team.lock!
    self.number = team.agent_versions.maximum(:number).to_i + 1
  end

  # Only the version pointer changes, so the team validations (e.g. an inbox now linked to
  # another bot) are not the version's to pass: they would fail its save with no error to show.
  def activate
    team.active_version = self
    team.save!(validate: false)
  end
end
