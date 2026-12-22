# The tools (actions on the conversation) the agent of a version may call (AgentVersion#tools),
# read with their defaults: a tool missing from the hash is off. Each tool has its own list of
# allowed values, which the tool checks the model arguments against (AutomatoAgents::Tools):
# add_label applies only the labels of the account chosen here.
class AutomatoAgents::AgentTools
  TOOLS = %w[add_label].freeze
  MAX_LABELS = 50
  # A Label title is a string column; the Chatwoot form keeps it short.
  LABEL_MAX_CHARS = 255

  # The stored shape, checked by JsonSchemaValidator on AgentVersion.
  SCHEMA = {
    'type' => 'object',
    'properties' => {
      'add_label' => {
        'type' => 'object',
        'properties' => {
          'enabled' => { 'type' => 'boolean' },
          'labels' => {
            'type' => 'array', 'maxItems' => MAX_LABELS, 'uniqueItems' => true,
            'items' => { 'type' => 'string', 'minLength' => 1, 'maxLength' => LABEL_MAX_CHARS }
          }
        },
        'required' => ['enabled'],
        'additionalProperties' => false
      }
    },
    'additionalProperties' => false
  }.freeze

  def self.valid_shape?(data)
    schemer.valid?(data)
  end

  def self.schemer
    @schemer ||= JSONSchemer.schema(SCHEMA)
  end

  # data: the stored hash (AgentVersion#tools), or nil for a team without a version.
  def initialize(data)
    @data = (data || {}).deep_stringify_keys
  end

  def enabled?(tool)
    tool_data(tool)['enabled'] == true
  end

  # The tools the agent may call, in a fixed order.
  def enabled_tools
    TOOLS.select { |tool| enabled?(tool) }
  end

  # The label titles add_label may apply.
  def labels
    Array(tool_data('add_label')['labels'])
  end

  # A tool stored out of shape (only on a version being rejected, re-rendered in its form) reads as off.
  def tool_data(tool)
    data = @data[tool]
    data.is_a?(Hash) ? data : {}
  end
end
