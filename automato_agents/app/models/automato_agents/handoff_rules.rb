# The human handoff rules of an agent version (AgentVersion#handoff_rules), read with their
# defaults. Each rule the agent can choose (DECISION_RULES) has a message for the customer and a
# destination: a team or an agent of the account, or none (only leaves the bot). outside_hours
# only swaps the message of any handoff while the inbox is out of office.
#
# A rule missing from the hash is off, except human_request: without it (every version saved
# before the rules existed, and a team without a version) a request for a person is still handed
# off, with the default message and no destination.
class AutomatoAgents::HandoffRules
  DECISION_RULES = %w[human_request unknown_answer sensitive_topics].freeze
  RULES = (DECISION_RULES + %w[outside_hours]).freeze
  DESTINATION_TYPES = %w[team agent none].freeze
  MESSAGE_MAX_CHARS = 1000
  MAX_TOPICS = 20
  TOPIC_MAX_CHARS = 200
  AFTER_RANGE = (1..5)

  DESTINATION_SCHEMA = {
    'type' => 'object',
    'properties' => {
      'type' => { 'type' => 'string', 'enum' => DESTINATION_TYPES },
      'id' => { 'type' => 'integer' }
    },
    'required' => ['type'],
    'additionalProperties' => false
  }.freeze

  # The stored shape, checked by JsonSchemaValidator on AgentVersion.
  SCHEMA = {
    'type' => 'object',
    'properties' => {
      'human_request' => {
        'type' => 'object',
        'properties' => {
          'enabled' => { 'type' => 'boolean' },
          'message' => { 'type' => 'string', 'maxLength' => MESSAGE_MAX_CHARS },
          'destination' => DESTINATION_SCHEMA
        },
        'required' => ['enabled'],
        'additionalProperties' => false
      },
      'unknown_answer' => {
        'type' => 'object',
        'properties' => {
          'enabled' => { 'type' => 'boolean' },
          'after' => { 'type' => 'integer', 'minimum' => AFTER_RANGE.min, 'maximum' => AFTER_RANGE.max },
          'message' => { 'type' => 'string', 'maxLength' => MESSAGE_MAX_CHARS },
          'destination' => DESTINATION_SCHEMA
        },
        'required' => ['enabled'],
        'additionalProperties' => false
      },
      'sensitive_topics' => {
        'type' => 'object',
        'properties' => {
          'enabled' => { 'type' => 'boolean' },
          'topics' => { 'type' => 'array', 'maxItems' => MAX_TOPICS, 'items' => { 'type' => 'string', 'maxLength' => TOPIC_MAX_CHARS } },
          'message' => { 'type' => 'string', 'maxLength' => MESSAGE_MAX_CHARS },
          'destination' => DESTINATION_SCHEMA
        },
        'required' => ['enabled'],
        'additionalProperties' => false
      },
      'outside_hours' => {
        'type' => 'object',
        'properties' => {
          'enabled' => { 'type' => 'boolean' },
          'message' => { 'type' => 'string', 'maxLength' => MESSAGE_MAX_CHARS }
        },
        'required' => ['enabled'],
        'additionalProperties' => false
      }
    },
    'additionalProperties' => false
  }.freeze

  NO_DESTINATION = { 'type' => 'none' }.freeze
  # Customer-facing, so pt-BR like the message defaults of the account (AccountSetting): turns run
  # in jobs with the app default locale (en), whatever the operation locale is.
  DEFAULT_HUMAN_REQUEST_MESSAGE = 'Certo! Vou te passar para uma pessoa da nossa equipe, que vai continuar o seu atendimento por aqui.'.freeze

  def self.valid_shape?(data)
    schemer.valid?(data)
  end

  def self.schemer
    @schemer ||= JSONSchemer.schema(SCHEMA)
  end

  # data: the stored hash (AgentVersion#handoff_rules), or nil for a team without a version.
  def initialize(data)
    @data = (data || {}).deep_stringify_keys
  end

  def enabled?(rule)
    rule_data(rule)['enabled'] == true
  end

  # The rules the agent may choose in a turn, in a fixed order.
  def enabled_decision_rules
    DECISION_RULES.select { |rule| enabled?(rule) }
  end

  def message(rule)
    rule_data(rule)['message'].to_s
  end

  def destination(rule)
    rule_data(rule)['destination'] || NO_DESTINATION
  end

  # The unknown answer of the conversation that hands it off (1 = the first one).
  def after
    rule_data('unknown_answer')['after'] || AFTER_RANGE.min
  end

  def topics
    Array(rule_data('sensitive_topics')['topics'])
  end

  def rule_data(rule)
    return default_human_request if rule == 'human_request' && !@data.key?('human_request')

    # a rule out of shape (only on a version being rejected, re-rendered in its form) reads as off
    data = @data[rule]
    data.is_a?(Hash) ? data : {}
  end

  private

  def default_human_request
    { 'enabled' => true, 'message' => DEFAULT_HUMAN_REQUEST_MESSAGE, 'destination' => NO_DESTINATION }
  end
end
