require 'administrate/base_dashboard'

# The agent turns, read-only (no form). Nothing is searchable: the list has its own filters
# (SuperAdmin::AutomatoAgents::RunsController).
class AutomatoAgents::RunDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    created_at: Field::DateTime,
    account: Field::BelongsTo,
    team: Field::BelongsTo,
    conversation: AutomatoAgents::RunConversationField,
    status: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::Run::STATUSES, i18n_scope: 'automato_agents.run_statuses', searchable: false
    ),
    trigger_message_id: Field::Number,
    started_at: Field::DateTime,
    finished_at: Field::DateTime,
    duration_ms: Field::Number.with_options(getter: lambda { |field|
      run = field.resource
      ((run.finished_at - run.started_at) * 1000).round if run.started_at && run.finished_at
    }),
    cost_usd: Field::Number.with_options(decimals: 6, prefix: 'US$ '),
    error_class: Field::String.with_options(searchable: false),
    error_message: Field::Text.with_options(searchable: false),
    steps: AutomatoAgents::RunStepsField
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    created_at
    account
    team
    conversation
    status
    duration_ms
    cost_usd
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    account
    team
    conversation
    status
    trigger_message_id
    started_at
    finished_at
    duration_ms
    cost_usd
    error_class
    error_message
    steps
  ].freeze

  FORM_ATTRIBUTES = [].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(run)
    I18n.t('automato_agents.super_admin.runs.title', id: run.id)
  end
end
