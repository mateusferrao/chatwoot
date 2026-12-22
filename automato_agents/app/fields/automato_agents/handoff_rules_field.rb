require 'administrate/field/base'

# The human handoff rules of an agent version (AutomatoAgents::HandoffRules) as structured
# fields: on/off, message, destination (a team or an agent of the account of the version's team,
# or none), the unknown answer count and the sensitive topics, one per line. The form posts each
# destination as "team:<id>", "agent:<id>" or "none" (Administrate reads a nested "type" key as
# a polymorphic value); .stored_value turns the posted rules into the stored hash.
class AutomatoAgents::HandoffRulesField < Administrate::Field::Base
  RULES_WITH_DESTINATION = AutomatoAgents::HandoffRules::DECISION_RULES
  DESTINATION_VALUE = /\A(team|agent):(\d+)\z/

  def self.permitted_attribute(_attribute, _options = nil)
    {
      handoff_rules: {
        'human_request' => %i[enabled message destination],
        'unknown_answer' => %i[enabled message destination after],
        'sensitive_topics' => %i[enabled message destination topics],
        'outside_hours' => %i[enabled message]
      }
    }
  end

  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  # posted: the permitted handoff_rules params (blank strings already nil). A rule posted in another
  # shape (e.g. a list) is kept as posted, for the version validation to reject.
  def self.stored_value(posted)
    posted.to_h.slice(*AutomatoAgents::HandoffRules::RULES).to_h do |rule, values|
      [rule, values.is_a?(Hash) ? stored_rule(rule, values) : values]
    end
  end

  def self.stored_rule(rule, values)
    stored = { 'enabled' => values['enabled'] == '1' }
    stored['message'] = values['message'].strip if values['message'].present?
    stored['destination'] = stored_destination(values['destination']) if RULES_WITH_DESTINATION.include?(rule)
    # a value that is not a number is kept, for the version validation to reject
    stored['after'] = Integer(values['after'], exception: false) || values['after'] if values['after']
    stored['topics'] = values['topics'].to_s.lines.map(&:strip).compact_blank if rule == 'sensitive_topics'
    stored
  end

  # Any other value is kept as the type, which the version validation rejects.
  def self.stored_destination(value)
    match = DESTINATION_VALUE.match(value.to_s)
    return { 'type' => match[1], 'id' => match[2].to_i } if match

    { 'type' => value.presence || 'none' }
  end

  def rules
    @rules ||= AutomatoAgents::HandoffRules.new(data)
  end

  def rule_names
    AutomatoAgents::HandoffRules::RULES
  end

  def destination?(rule)
    RULES_WITH_DESTINATION.include?(rule)
  end

  def destination_value(rule)
    destination = rules.destination(rule)
    destination['type'] == 'none' ? 'none' : "#{destination['type']}:#{destination['id']}"
  end

  # Grouped options for the destination select: the teams of the account of the version's team
  # and the agents a handoff can assign (Team#handoff_agents). Without a team yet, only "none".
  def destination_options
    none = [[I18n.t('automato_agents.super_admin.handoff_rules.no_destination'), 'none']]
    return [['', none]] if account.nil?

    [
      ['', none],
      [I18n.t('automato_agents.super_admin.handoff_rules.teams'), account.teams.order(:name).map { |team| [team.name, "team:#{team.id}"] }],
      [I18n.t('automato_agents.super_admin.handoff_rules.agents'),
       resource.team.handoff_agents.order(:name).map { |user| [user.name, "agent:#{user.id}"] }]
    ]
  end

  def account?
    account.present?
  end

  # The name of a handoff destination (HandoffRules#destination) of the account; also shown by the
  # playground for a simulated handoff.
  def self.destination_name(destination, account)
    case destination['type']
    when 'team' then named_destination(account&.teams, destination['id'], :removed_team)
    when 'agent' then named_destination(account&.users, destination['id'], :removed_agent)
    else I18n.t('automato_agents.super_admin.handoff_rules.no_destination')
    end
  end

  def self.named_destination(records, id, removed_key)
    records&.find_by(id: id)&.name || I18n.t("automato_agents.super_admin.handoff_rules.#{removed_key}", id: id)
  end
  private_class_method :named_destination

  def destination_label(rule)
    self.class.destination_name(rules.destination(rule), account)
  end

  private

  def account
    resource.team&.account
  end
end
