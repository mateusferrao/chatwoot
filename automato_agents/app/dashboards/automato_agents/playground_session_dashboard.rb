require 'administrate/base_dashboard'

# The playground sessions (test conversations with the agent of a team). The session page and the
# form to open one are views of their own (SuperAdmin::AutomatoAgents::PlaygroundSessionsController);
# a session is opened with a team and one of its versions, and never edited nor destroyed.
class AutomatoAgents::PlaygroundSessionDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    account: Field::BelongsTo,
    team: Field::BelongsTo,
    agent_version: Field::BelongsTo,
    # a String, not a BelongsTo: the author is a SuperAdmin, a User without routes of its own
    author: Field::String.with_options(getter: ->(field) { field.resource.author&.name }, searchable: false),
    handed_off_rule: Field::String.with_options(
      getter: ->(field) { I18n.t("automato_agents.handoff.rules.#{field.resource.handed_off_rule}") if field.resource.handed_off? },
      searchable: false
    ),
    created_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    account
    team
    agent_version
    author
    handed_off_rule
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    account
    team
    agent_version
    author
    handed_off_rule
    created_at
  ].freeze

  # the account and the author are set when opening it
  FORM_ATTRIBUTES = %i[
    team
    agent_version
  ].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(session)
    I18n.t('automato_agents.super_admin.playground_sessions.title', id: session.id)
  end
end
