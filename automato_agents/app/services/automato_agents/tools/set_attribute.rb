# Writes a custom attribute of the conversation or of its contact, among the keys chosen in the
# version (AgentTools#conversation_attributes, #contact_attributes) whose definition the account
# still has with that model (a definition deleted since the version was saved is left out). The
# value is checked by the display type of the definition (AutomatoAgents::Tools::AttributeValue)
# and merged into the custom attributes, keeping the other keys, as the team bot. A key out of the
# list or a value out of the type writes nothing, and the model is told the valid keys or the
# expected format, so it can try again within the tool rounds of the turn. Without any
# definition left, the tool is not offered.
class AutomatoAgents::Tools::SetAttribute < AutomatoAgents::Tools::Base
  NAME = 'definir_atributo'.freeze
  ATTRIBUTE = 'atributo'.freeze
  VALUE = 'valor'.freeze
  DESCRIPTION = 'Grava um atributo da conversa ou do contato, para a equipe. O cliente não vê os atributos.'.freeze
  INSTRUCTION = "- #{NAME}: assim que o cliente informar o valor de um dos atributos, grave-o, no formato do atributo. " \
                'Não diga ao cliente que gravou um atributo.'.freeze
  OWNERS = { 'conversation_attribute' => 'conversation', 'contact_attribute' => 'contact' }.freeze
  DESCRIPTION_MAX_CHARS = 150
  OWNER_LABELS = { 'conversation_attribute' => 'da conversa', 'contact_attribute' => 'do contato' }.freeze

  def self.trace_value(input)
    input.to_h[ATTRIBUTE].to_s
  end

  def self.done_summary(output)
    "atributo #{output['attribute']} #{OWNER_LABELS.fetch(OWNERS.key(output['owner']))}"
  end

  def description
    DESCRIPTION
  end

  def available?
    definitions.any?
  end

  # The allowed keys and the format of each go in the parameter descriptions; the tool checks the
  # values in code.
  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        ATTRIBUTE => { 'type' => 'string', 'description' => "Um destes atributos, escrito exatamente assim: #{definitions.keys.join(', ')}." },
        VALUE => { 'type' => 'string', 'description' => "O valor, no formato do atributo:\n#{formats}" }
      },
      'required' => [ATTRIBUTE, VALUE],
      'additionalProperties' => false
    }
  end

  private

  def call_tool(arguments)
    definition = definitions[arguments[ATTRIBUTE.to_sym].to_s.strip]
    return invalid_attribute unless definition

    attribute_value = AutomatoAgents::Tools::AttributeValue.new(definition)
    value = attribute_value.cast(arguments[VALUE.to_sym])
    return invalid_value(definition, attribute_value) if value.equal?(AutomatoAgents::Tools::AttributeValue::INVALID)

    details = { attribute: definition.attribute_key, owner: OWNERS.fetch(definition.attribute_model), value: value }
    written = @simulated ? simulate(details) : write(definition, value)
    return rejected(details) unless written
    return unchanged(details) if written == :unchanged

    Result.new(status: 'saved', message: "Atributo \"#{definition.attribute_key}\" gravado.", details: details)
  end

  # Merged under the row lock, so a concurrent write of another key is kept. Reloaded first: the
  # lock refuses a record with changes not saved (e.g. the display_id the database assigned).
  # Returns :unchanged when the record already has the value, otherwise whether it was saved.
  def write(definition, value)
    record = definition.conversation_attribute? ? @conversation : @conversation.contact
    as_team_bot do
      record.reload.with_lock do
        next :unchanged if record.custom_attributes.to_h[definition.attribute_key] == value

        record.update(custom_attributes: record.custom_attributes.merge(definition.attribute_key => value))
      end
    end
  end

  # The value the last simulated write of the key in the session left stands for the record.
  def simulate(details)
    last = last_simulated_output('saved') { |output| output['attribute'] == details[:attribute] }
    last && last['value'] == details[:value] ? :unchanged : true
  end

  def unchanged(details)
    Result.new(status: 'unchanged', message: "O atributo \"#{details[:attribute]}\" já tinha esse valor.", details: details)
  end

  def invalid_attribute
    Result.new(
      status: 'invalid',
      message: "Atributo inválido: nada foi gravado. Use um destes, escrito exatamente assim: #{definitions.keys.join(', ')}."
    )
  end

  def invalid_value(definition, attribute_value)
    Result.new(
      status: 'invalid_value',
      message: "Valor inválido para \"#{definition.attribute_key}\": nada foi gravado. Formato esperado: #{attribute_value.format_hint}.",
      details: { attribute: definition.attribute_key }
    )
  end

  # The record did not pass its own validations (e.g. a contact with an invalid phone number saved before).
  def rejected(details)
    Result.new(status: 'rejected', message: "Não foi possível gravar \"#{details[:attribute]}\": nada foi gravado.", details: details.except(:value))
  end

  def formats
    definitions.values.map do |definition|
      owner = OWNER_LABELS.fetch(definition.attribute_model)
      hint = AutomatoAgents::Tools::AttributeValue.new(definition).format_hint
      about = ["#{account_text(definition.attribute_display_name, DESCRIPTION_MAX_CHARS)}, #{owner}", attribute_description(definition)].compact
      "- #{definition.attribute_key} (#{about.join('; ')}): #{hint}"
    end.join("\n")
  end

  # The description the account gave the attribute, as data, nil without one.
  def attribute_description(definition)
    "descrição: #{account_text(definition.attribute_description, DESCRIPTION_MAX_CHARS)}" if definition.attribute_description.present?
  end

  # The definitions of the version keys the account still has, by key, in the order of the
  # version; read once per turn. A key is in one list only (AgentToolsValidator).
  def definitions
    @definitions ||= begin
      chosen = { 'conversation_attribute' => @config.conversation_attributes, 'contact_attribute' => @config.contact_attributes }
      account_definitions = @run.account.custom_attribute_definitions
      found = chosen.map { |attribute_model, keys| account_definitions.where(attribute_model: attribute_model, attribute_key: keys) }
                    .reduce(:or).index_by(&:attribute_key)
      chosen.values.flatten.filter_map { |key| found[key] }.index_by(&:attribute_key)
    end
  end
end
