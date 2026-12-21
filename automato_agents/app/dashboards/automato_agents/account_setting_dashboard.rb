require 'administrate/base_dashboard'

class AutomatoAgents::AccountSettingDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    # one setting per account: the new form offers only the accounts without one
    account: Field::BelongsTo.with_options(
      searchable: true,
      searchable_fields: [:name],
      order: 'id DESC',
      scope: -> { Account.where.not(id: AutomatoAgents::AccountSetting.select(:account_id)) }
    ),
    enabled: Field::Boolean,
    default_model: Field::String,
    cheaper_model: Field::String,
    fallback_message: Field::Text,
    budget_exceeded_message: Field::Text,
    unsupported_input_message: Field::Text,
    # decimals typed as text, the input the Super Admin styles (blank budget: no budget)
    monthly_budget_brl: Field::String.with_options(searchable: false),
    usd_brl_rate: Field::String.with_options(searchable: false),
    spread_percent: Field::String.with_options(searchable: false),
    monthly_spend: AutomatoAgents::MonthlySpendField,
    budget_policy: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::AccountSetting::BUDGET_POLICIES, i18n_scope: 'automato_agents.budget_policies'
    ),
    debounce_seconds: Field::Number.with_options(searchable: false),
    history_messages_limit: Field::Number.with_options(searchable: false),
    media_model: Field::String,
    pdf_engine: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::AccountSetting::PDF_ENGINES, i18n_scope: 'automato_agents.pdf_engines'
    ),
    media_max_file_mb: Field::Number.with_options(searchable: false),
    embedding_model: Field::String,
    knowledge_pdf_engine: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::AccountSetting::KNOWLEDGE_PDF_ENGINES, i18n_scope: 'automato_agents.pdf_engines'
    ),
    knowledge_max_file_mb: Field::Number.with_options(searchable: false),
    knowledge_top_k: Field::Number.with_options(searchable: false),
    knowledge_min_similarity: Field::String.with_options(searchable: false),
    unknown_answer_guide: Field::Text,
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    account
    enabled
    default_model
    monthly_budget_brl
    budget_policy
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    account
    enabled
    default_model
    cheaper_model
    fallback_message
    monthly_spend
    monthly_budget_brl
    usd_brl_rate
    spread_percent
    budget_policy
    budget_exceeded_message
    unsupported_input_message
    debounce_seconds
    history_messages_limit
    media_model
    pdf_engine
    media_max_file_mb
    embedding_model
    knowledge_pdf_engine
    knowledge_max_file_mb
    knowledge_top_k
    knowledge_min_similarity
    unknown_answer_guide
    created_at
    updated_at
  ].freeze

  BUSINESS_ATTRIBUTES = %i[
    enabled
    default_model
    cheaper_model
    fallback_message
    monthly_budget_brl
    usd_brl_rate
    spread_percent
    budget_policy
    budget_exceeded_message
    unsupported_input_message
    debounce_seconds
    history_messages_limit
    media_model
    pdf_engine
    media_max_file_mb
    embedding_model
    knowledge_pdf_engine
    knowledge_max_file_mb
    knowledge_top_k
    knowledge_min_similarity
    unknown_answer_guide
  ].freeze

  # the account of a setting does not change
  FORM_ATTRIBUTES_NEW = [:account, *BUSINESS_ATTRIBUTES].freeze
  FORM_ATTRIBUTES_EDIT = BUSINESS_ATTRIBUTES
  FORM_ATTRIBUTES = FORM_ATTRIBUTES_NEW

  COLLECTION_FILTERS = {}.freeze

  def display_resource(setting)
    setting.account.name
  end
end
