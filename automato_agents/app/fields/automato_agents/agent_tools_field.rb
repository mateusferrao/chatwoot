require 'administrate/field/base'

# The tools (actions) of an agent version (AutomatoAgents::AgentTools) as structured fields: each
# tool on or off, with its lists as checkboxes (AgentTools::LISTS): add_label with the labels of
# the account of the version's team, set_attribute with the custom attributes of that account, of
# the conversation and of the contact, update_contact with the contact fields and set_priority
# with the priorities. .stored_value turns the posted tools into the stored hash.
class AutomatoAgents::AgentToolsField < Administrate::Field::Base
  # The attribute models set_attribute lists, by the list that holds their keys.
  ATTRIBUTE_LISTS = { 'conversation_attributes' => 'conversation_attribute', 'contact_attributes' => 'contact_attribute' }.freeze

  def self.permitted_attribute(_attribute, _options = nil)
    tools = AutomatoAgents::AgentTools::LISTS.transform_values do |lists|
      [:enabled, lists.to_h { |list| [list.to_sym, []] }]
    end
    { tools: tools }
  end

  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  # posted: the permitted tools params (blank strings already nil). The form posts an empty value
  # in each list so that nothing checked still posts the list. A tool posted in another shape
  # (e.g. a list) is kept as posted, for the version validation to reject.
  def self.stored_value(posted)
    posted.to_h.slice(*AutomatoAgents::AgentTools::TOOLS).to_h do |tool, values|
      next [tool, values] unless values.is_a?(Hash)

      lists = AutomatoAgents::AgentTools::LISTS.fetch(tool).index_with { |list| Array(values[list]).compact_blank }
      [tool, { 'enabled' => values['enabled'] == '1', **lists }]
    end
  end

  def tools
    @tools ||= AutomatoAgents::AgentTools.new(data)
  end

  def tool_names
    AutomatoAgents::AgentTools::TOOLS
  end

  def lists_of(tool)
    AutomatoAgents::AgentTools::LISTS.fetch(tool)
  end

  # The values of a list of a tool as [value, label, checked], to choose from: the ones of the
  # account (or of the fixed set) and the ones of the version no longer in it (deleted since),
  # still checked so the validation tells why the version cannot be saved with them.
  def choices(tool, list)
    chosen = chosen_values(tool, list)
    available = available_options(list)
    missing = chosen - available.map(&:first)
    (available + missing.map { |value| [value, value] }).map { |value, label| [value, label, chosen.include?(value)] }
  end

  # The chosen values of a list of a tool, as the show page reads them: the contact fields and the
  # priorities by their names.
  def chosen_labels(tool, list)
    labels = available_options(list).to_h
    chosen_values(tool, list).map { |value| %w[fields priorities].include?(list) ? labels.fetch(value, value) : value }
  end

  def account?
    account.present?
  end

  private

  def chosen_values(tool, list)
    Array(tools.tool_data(tool)[list])
  end

  # [value, label] of each value to choose from.
  def available_options(list)
    @available_options ||= {}
    @available_options[list] ||= case list
                                 when 'labels' then account_labels
                                 when *ATTRIBUTE_LISTS.keys then account_attributes(ATTRIBUTE_LISTS.fetch(list))
                                 when 'fields' then translated(AutomatoAgents::AgentTools::CONTACT_FIELDS, 'contact_fields')
                                 when 'priorities' then translated(AutomatoAgents::AgentTools::PRIORITIES.reverse, 'priorities')
                                 end
  end

  def account_labels
    return [] unless account

    account.labels.pluck(:title).map { |title| [title, title] }
  end

  def account_attributes(attribute_model)
    return [] unless account

    account.custom_attribute_definitions.where(attribute_model: attribute_model).order(:attribute_display_name)
           .pluck(:attribute_key, :attribute_display_name, :attribute_display_type)
           .map { |key, name, type| [key, "#{name} (#{key}, #{I18n.t("automato_agents.attribute_types.#{type}")})"] }
  end

  def translated(values, scope)
    values.map { |value| [value, I18n.t("automato_agents.#{scope}.#{value}")] }
  end

  def account
    resource.team&.account
  end
end
