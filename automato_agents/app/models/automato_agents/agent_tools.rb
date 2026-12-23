# The tools (actions on the conversation) the agent of a version may call (AgentVersion#tools),
# read with their defaults: a tool missing from the hash is off. Each tool has its own lists of
# allowed values, which the tool checks the model arguments against (AutomatoAgents::Tools):
# - add_label: the labels of the account chosen here;
# - private_note: no list, only on or off;
# - set_attribute: the custom attribute keys of the account chosen here, of the conversation or of
#   the contact (CustomAttributeDefinition#attribute_model);
# - update_contact: the contact fields chosen here, among CONTACT_FIELDS;
# - set_priority: the conversation priorities chosen here, among PRIORITIES.
# The values are checked against the account and those sets by AutomatoAgents::AgentToolsValidator.
class AutomatoAgents::AgentTools
  TOOLS = %w[add_label private_note set_attribute update_contact set_priority].freeze
  # The lists of each tool, by their key in the stored hash.
  LISTS = {
    'add_label' => %w[labels],
    'private_note' => [],
    'set_attribute' => %w[conversation_attributes contact_attributes],
    'update_contact' => %w[fields],
    'set_priority' => %w[priorities]
  }.freeze
  MAX_LABELS = 50
  # A Label title is a string column; the Chatwoot form keeps it short.
  LABEL_MAX_CHARS = 255
  MAX_ATTRIBUTES = 50
  # A CustomAttributeDefinition#attribute_key is a string column.
  ATTRIBUTE_KEY_MAX_CHARS = 255
  # The phone number is the WhatsApp identity of the contact: never updated by the agent.
  CONTACT_FIELDS = %w[email name].freeze
  # Conversation#priority, lowest first.
  PRIORITIES = %w[low medium high urgent].freeze
  # The values stored in a list (contact fields, priorities) before they are checked against their set.
  VALUE_MAX_CHARS = 50

  # A tool on or off, with its lists.
  def self.tool_schema(lists = {})
    {
      'type' => 'object',
      'properties' => { 'enabled' => { 'type' => 'boolean' }, **lists },
      'required' => ['enabled'],
      'additionalProperties' => false
    }
  end

  def self.list_schema(max_items, max_chars)
    {
      'type' => 'array', 'maxItems' => max_items, 'uniqueItems' => true,
      'items' => { 'type' => 'string', 'minLength' => 1, 'maxLength' => max_chars }
    }
  end
  private_class_method :tool_schema, :list_schema

  # The stored shape, checked by JsonSchemaValidator on AgentVersion.
  SCHEMA = {
    'type' => 'object',
    'properties' => {
      'add_label' => tool_schema('labels' => list_schema(MAX_LABELS, LABEL_MAX_CHARS)),
      'private_note' => tool_schema,
      'set_attribute' => tool_schema(
        'conversation_attributes' => list_schema(MAX_ATTRIBUTES, ATTRIBUTE_KEY_MAX_CHARS),
        'contact_attributes' => list_schema(MAX_ATTRIBUTES, ATTRIBUTE_KEY_MAX_CHARS)
      ),
      'update_contact' => tool_schema('fields' => list_schema(CONTACT_FIELDS.size, VALUE_MAX_CHARS)),
      'set_priority' => tool_schema('priorities' => list_schema(PRIORITIES.size, VALUE_MAX_CHARS))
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
    list('add_label', 'labels')
  end

  # The attribute keys of the conversation set_attribute may write.
  def conversation_attributes
    list('set_attribute', 'conversation_attributes')
  end

  # The attribute keys of the contact set_attribute may write.
  def contact_attributes
    list('set_attribute', 'contact_attributes')
  end

  # The contact fields update_contact may write.
  def contact_fields
    list('update_contact', 'fields')
  end

  # The priorities set_priority may set.
  def priorities
    list('set_priority', 'priorities')
  end

  # A tool stored out of shape (only on a version being rejected, re-rendered in its form) reads as off.
  def tool_data(tool)
    data = @data[tool]
    data.is_a?(Hash) ? data : {}
  end

  private

  def list(tool, key)
    Array(tool_data(tool)[key])
  end
end
