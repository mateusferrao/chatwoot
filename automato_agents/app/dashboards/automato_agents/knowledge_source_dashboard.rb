require 'administrate/base_dashboard'

class AutomatoAgents::KnowledgeSourceDashboard < Administrate::BaseDashboard
  # The beginning of the extracted text shown on the source page.
  EXTRACTED_TEXT_PREVIEW_CHARS = 5_000

  ATTRIBUTE_TYPES = {
    id: Field::Number,
    team: Field::BelongsTo.with_options(searchable: true, searchable_fields: [:name], order: 'name'),
    kind: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::KnowledgeSource::KINDS, i18n_scope: 'automato_agents.knowledge_source_kinds'
    ),
    title: Field::String,
    answer: Field::Text.with_options(searchable: false),
    file: AutomatoAgents::KnowledgeFileField,
    status: AutomatoAgents::TranslatedSelectField.with_options(
      collection: AutomatoAgents::KnowledgeSource::STATUSES, i18n_scope: 'automato_agents.knowledge_source_statuses', searchable: false
    ),
    error_message: Field::Text.with_options(searchable: false),
    chunks_count: Field::Number.with_options(searchable: false),
    embedding_model: Field::String.with_options(searchable: false),
    processed_at: Field::DateTime,
    extracted_text: Field::Text.with_options(
      getter: ->(field) { field.resource.extracted_text&.first(EXTRACTED_TEXT_PREVIEW_CHARS) }, searchable: false
    ),
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    team
    title
    kind
    status
    chunks_count
    processed_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    team
    kind
    title
    answer
    file
    status
    error_message
    chunks_count
    embedding_model
    processed_at
    extracted_text
    created_at
    updated_at
  ].freeze

  # the team and the kind of a source do not change; the status and the rest are set by the ingestion
  FORM_ATTRIBUTES_NEW = %i[
    team
    kind
    title
    file
    answer
  ].freeze
  FORM_ATTRIBUTES_EDIT = %i[
    title
    file
    answer
  ].freeze
  FORM_ATTRIBUTES = FORM_ATTRIBUTES_NEW

  COLLECTION_FILTERS = {}.freeze

  def display_resource(source)
    source.title
  end
end
