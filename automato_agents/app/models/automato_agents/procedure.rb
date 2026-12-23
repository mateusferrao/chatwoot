# A form procedure of an agent version (AgentVersion#procedures, a list with one procedure at most
# for now): the fields the agent collects in the conversation, each checked in code by its type
# (AutomatoAgents::ProcedureField, AutomatoAgents::Procedures::FieldValue), and what the code does
# once every required field is valid or not informed (on_complete): labels by option, a private
# note from a template, a priority by option, the contact e-mail, custom attributes and the handoff
# with its own message and destination (AutomatoAgents::Procedures::Completion). The model leads the
# conversation and records each value with a tool (AutomatoAgents::Tools::RecordField); it never
# decides what is valid nor when the procedure ends.
#
# The stored shape is checked by SCHEMA and the account values by AutomatoAgents::ProceduresValidator.
class AutomatoAgents::Procedure
  FIELD_TYPES = %w[email phone cpf text choice].freeze
  MAX_PROCEDURES = 1
  MAX_FIELDS = 10
  MAX_OPTIONS = 20
  # A key the model and the note template name a field (or an option) by: snake_case.
  KEY_PATTERN = '^[a-z][a-z0-9_]{0,39}$'.freeze
  ATTEMPTS_RANGE = (1..5)
  DEFAULT_MAX_ATTEMPTS = 2
  TEXT_MAX_CHARS_RANGE = (1..1000)
  DEFAULT_TEXT_MAX_CHARS = 500
  LABEL_MAX_CHARS = 100
  QUESTION_MAX_CHARS = 300
  START_MAX_CHARS = 500
  INTRO_MAX_CHARS = 2000
  NOTE_TEMPLATE_MAX_CHARS = 1000
  # Customer-facing (it goes in the note the team reads), so pt-BR like the other message defaults.
  DEFAULT_NOT_INFORMED_TEXT = 'não soube informar'.freeze
  # The rule a procedure handoff is recorded by (the handoff step, the playground session).
  HANDOFF_RULE = 'procedure_completed'.freeze

  def self.key_schema
    { 'type' => 'string', 'pattern' => KEY_PATTERN }
  end

  def self.text_schema(max_chars, min_chars: 1)
    { 'type' => 'string', 'minLength' => min_chars, 'maxLength' => max_chars }
  end

  # { field key => { option value => value } }
  def self.by_option_schema(value_schema)
    { 'type' => 'object', 'additionalProperties' => { 'type' => 'object', 'additionalProperties' => value_schema } }
  end
  private_class_method :key_schema, :text_schema, :by_option_schema

  OPTION_SCHEMA = {
    'type' => 'object',
    'properties' => { 'value' => key_schema, 'label' => text_schema(LABEL_MAX_CHARS) },
    'required' => %w[value label],
    'additionalProperties' => false
  }.freeze

  FIELD_SCHEMA = {
    'type' => 'object',
    'properties' => {
      'key' => key_schema,
      'label' => text_schema(LABEL_MAX_CHARS),
      'question' => text_schema(QUESTION_MAX_CHARS),
      'type' => { 'type' => 'string', 'enum' => FIELD_TYPES },
      'required' => { 'type' => 'boolean' },
      'max_attempts' => { 'type' => 'integer', 'minimum' => ATTEMPTS_RANGE.min, 'maximum' => ATTEMPTS_RANGE.max },
      'max_chars' => { 'type' => 'integer', 'minimum' => TEXT_MAX_CHARS_RANGE.min, 'maximum' => TEXT_MAX_CHARS_RANGE.max },
      'options' => { 'type' => 'array', 'minItems' => 1, 'maxItems' => MAX_OPTIONS, 'items' => OPTION_SCHEMA }
    },
    'required' => %w[key label question type],
    'additionalProperties' => false
  }.freeze

  ON_COMPLETE_SCHEMA = {
    'type' => 'object',
    'properties' => {
      # nil: the option gets no label
      'labels_by_option' => by_option_schema('type' => %w[string null], 'maxLength' => AutomatoAgents::AgentTools::LABEL_MAX_CHARS),
      'note_template' => text_schema(NOTE_TEMPLATE_MAX_CHARS),
      'not_informed_text' => text_schema(LABEL_MAX_CHARS),
      'priority_by_option' => by_option_schema('type' => 'string', 'enum' => AutomatoAgents::AgentTools::PRIORITIES),
      'contact_email_field' => key_schema,
      # { field key => custom attribute key }
      'attributes' => {
        'type' => 'object',
        'additionalProperties' => text_schema(AutomatoAgents::AgentTools::ATTRIBUTE_KEY_MAX_CHARS)
      },
      'handoff' => {
        'type' => 'object',
        'properties' => {
          'message' => text_schema(AutomatoAgents::HandoffRules::MESSAGE_MAX_CHARS),
          'destination' => AutomatoAgents::HandoffRules::DESTINATION_SCHEMA
        },
        'required' => %w[message destination],
        'additionalProperties' => false
      }
    },
    'required' => ['handoff'],
    'additionalProperties' => false
  }.freeze

  PROCEDURE_SCHEMA = {
    'type' => 'object',
    'properties' => {
      'key' => key_schema,
      'name' => text_schema(LABEL_MAX_CHARS),
      'start' => text_schema(START_MAX_CHARS),
      'intro' => text_schema(INTRO_MAX_CHARS, min_chars: 0),
      'fields' => { 'type' => 'array', 'minItems' => 1, 'maxItems' => MAX_FIELDS, 'items' => FIELD_SCHEMA },
      'on_complete' => ON_COMPLETE_SCHEMA
    },
    'required' => %w[key name start fields on_complete],
    'additionalProperties' => false
  }.freeze

  # The stored shape (AgentVersion#procedures).
  SCHEMA = { 'type' => 'array', 'maxItems' => MAX_PROCEDURES, 'items' => PROCEDURE_SCHEMA }.freeze

  def self.schemer
    @schemer ||= JSONSchemer.schema(SCHEMA)
  end

  # The procedure of a version, nil without one (or for a team without a version). Only read once
  # the version passed its validations, so the shape is the stored one.
  def self.of(version)
    data = Array(version&.procedures).first
    new(data) if data.is_a?(Hash)
  end

  def initialize(data)
    @data = data.deep_stringify_keys
  end

  def key
    @data['key']
  end

  def name
    @data['name']
  end

  # When the agent starts the procedure, for the model.
  def start
    @data['start']
  end

  # Guidance for the model, nil without one.
  def intro
    @data['intro'].presence
  end

  def fields
    @fields ||= Array(@data['fields']).select { |field| field.is_a?(Hash) }.map { |field| AutomatoAgents::ProcedureField.new(field) }
  end

  def field(key)
    fields.find { |field| field.key == key }
  end

  def required_fields
    fields.select(&:required?)
  end

  # { field key => { option value => label title, or nil for none } }
  def labels_by_option
    hash_of(on_complete['labels_by_option'])
  end

  # { field key => { option value => priority } }
  def priority_by_option
    hash_of(on_complete['priority_by_option'])
  end

  # The template of the private note, nil without one.
  def note_template
    on_complete['note_template'].presence
  end

  def not_informed_text
    on_complete['not_informed_text'].presence || DEFAULT_NOT_INFORMED_TEXT
  end

  # The key of the e-mail field whose valid value goes to the contact, nil without one.
  def contact_email_field
    on_complete['contact_email_field'].presence
  end

  # { field key => custom attribute key }
  def attributes
    hash_of(on_complete['attributes'])
  end

  def handoff_message
    handoff['message'].to_s
  end

  def handoff_destination
    handoff['destination'] || AutomatoAgents::HandoffRules::NO_DESTINATION
  end

  private

  def on_complete
    hash_of(@data['on_complete'])
  end

  def handoff
    hash_of(on_complete['handoff'])
  end

  def hash_of(value)
    value.is_a?(Hash) ? value : {}
  end
end
