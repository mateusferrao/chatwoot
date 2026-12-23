require 'administrate/base_dashboard'

class AutomatoAgents::AgentVersionDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    team: Field::BelongsTo.with_options(searchable: true, searchable_fields: [:name], order: 'name'),
    number: Field::Number.with_options(searchable: false),
    active: Field::Boolean.with_options(getter: :active?, searchable: false),
    # saved without activating it, to be tried in the playground first
    draft: Field::Boolean.with_options(searchable: false),
    display_name: Field::String,
    persona: Field::Text,
    tone: Field::Text,
    instructions: Field::Text,
    greeting: Field::Text,
    max_response_chars: Field::Number.with_options(searchable: false),
    model: Field::String,
    handoff_rules: AutomatoAgents::HandoffRulesField,
    tools: AutomatoAgents::AgentToolsField,
    procedures: AutomatoAgents::ProceduresField,
    note: Field::Text,
    # a String, not a BelongsTo: the author is a SuperAdmin, a User without routes of its own
    author: Field::String.with_options(getter: ->(field) { field.resource.author&.name }, searchable: false),
    created_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    team
    number
    active
    draft
    display_name
    model
    note
    author
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    team
    number
    active
    draft
    display_name
    persona
    tone
    instructions
    greeting
    max_response_chars
    model
    handoff_rules
    tools
    procedures
    note
    author
    created_at
  ].freeze

  # the number, the account, the author and the activation are set when saving
  FORM_ATTRIBUTES = %i[
    team
    display_name
    persona
    tone
    instructions
    greeting
    max_response_chars
    model
    handoff_rules
    tools
    procedures
    note
    draft
  ].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(version)
    I18n.t('automato_agents.super_admin.active_version.version', number: version.number, name: version.display_name)
  end
end
