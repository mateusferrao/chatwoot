# Checks the lists of the tools of an AgentVersion (AutomatoAgents::AgentTools), once their shape
# passed the schema. A tool that is on needs something in its list. The values are checked on or
# off, so no value that never applies is stored:
# - add_label: labels of the account of the version;
# - set_attribute: custom attribute keys of the account, each with the model of its list (a key
#   of a contact attribute is not one of the conversation), and none chosen in both lists, since
#   the model names the attribute by its key;
# - update_contact: fields of AgentTools::CONTACT_FIELDS;
# - set_priority: priorities of AgentTools::PRIORITIES.
# Without a team the version has no account, and the team is already required.
class AutomatoAgents::AgentToolsValidator
  def self.validate(version)
    new(version).validate
  end

  def initialize(version)
    @version = version
    @tools = version.agent_tools
  end

  def validate
    validate_labels
    validate_attributes
    validate_in_set(@tools.contact_fields, AutomatoAgents::AgentTools::CONTACT_FIELDS, 'update_contact', :contact_fields)
    validate_in_set(@tools.priorities, AutomatoAgents::AgentTools::PRIORITIES, 'set_priority', :priorities)
  end

  private

  def validate_labels
    labels = @tools.labels
    add_error(:labels_blank) if @tools.enabled?('add_label') && labels.empty?
    return if account.nil? || labels.empty?

    missing = labels - account.labels.where(title: labels).pluck(:title)
    add_error(:labels_not_found, labels: missing.join(', ')) if missing.any?
  end

  def validate_attributes
    chosen = { 'conversation_attribute' => @tools.conversation_attributes, 'contact_attribute' => @tools.contact_attributes }
    add_error(:attributes_blank) if @tools.enabled?('set_attribute') && chosen.values.all?(&:empty?)
    both = chosen['conversation_attribute'] & chosen['contact_attribute']
    add_error(:attributes_in_both, attributes: both.join(', ')) if both.any?
    return if account.nil?

    chosen.each { |attribute_model, keys| validate_attributes_of_account(attribute_model, keys) }
  end

  def validate_attributes_of_account(attribute_model, keys)
    return if keys.empty?

    missing = keys - account.custom_attribute_definitions.where(attribute_model: attribute_model, attribute_key: keys).pluck(:attribute_key)
    add_error(:"#{attribute_model}s_not_found", attributes: missing.join(', ')) if missing.any?
  end

  # error: the prefix of the errors, :<error>_blank and :<error>_invalid.
  def validate_in_set(values, allowed, tool, error)
    add_error(:"#{error}_blank") if @tools.enabled?(tool) && values.empty?
    invalid = values - allowed
    add_error(:"#{error}_invalid", values: invalid.join(', ')) if invalid.any?
  end

  def add_error(type, **)
    @version.errors.add(:tools, type, **)
  end

  def account
    @version.account
  end
end
