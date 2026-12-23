# Updates a field of the contact of the conversation, among the ones chosen in the version
# (AgentTools#contact_fields: email and name; the phone number is the WhatsApp identity and is
# never updated), through the Contact model and its validations, as the team bot.
#
# Chatwoot keeps one contact per e-mail in an account, and merges contacts when one identifies
# itself with the e-mail of another (ContactIdentifyAction). The tool never does: an e-mail of
# another contact writes nothing, and the model is only told that the e-mail belongs to another
# contact, with nothing of that contact. A field out of the list, a value out of its format or one
# the Contact validations refuse writes nothing either, and the model is told why. A value the
# customer did not write in the conversation (Tools::CustomerText: an e-mail made up, a name not
# said nor in the profile) writes nothing (status not_in_conversation), so the model cannot fill the
# contact with a value of its own.
class AutomatoAgents::Tools::UpdateContact < AutomatoAgents::Tools::Base
  NAME = 'atualizar_contato'.freeze
  FIELD = 'campo'.freeze
  VALUE = 'valor'.freeze
  NAME_MAX_CHARS = 100
  # The name the model gives each field (AgentTools::CONTACT_FIELDS).
  FIELD_NAMES = { 'email' => 'email', 'name' => 'nome' }.freeze
  DESCRIPTION = 'Atualiza o e-mail ou o nome do cadastro do cliente.'.freeze
  INSTRUCTION = "- #{NAME}: quando o cliente escrever um dado do cadastro que esta ferramenta atualiza, grave-o como ele escreveu; " \
                'nunca grave um valor que ele não escreveu.'.freeze

  # customer_text: the Tools::CustomerText of the turn (none for a procedure action, whose value the
  # procedure already took from the customer).
  def self.build(**)
    new(**)
  end

  def initialize(customer_text: nil, **)
    super(**)
    @customer_text = customer_text
  end

  def self.trace_value(input)
    input.to_h[FIELD].to_s
  end

  # The field name in lowercase; an e-mail in lowercase, a name squished.
  def self.normalized_arguments(arguments)
    normalized = super
    field = normalized[FIELD].to_s.downcase
    normalized[FIELD] = field
    value = normalized[VALUE]
    return normalized unless value.is_a?(String)

    normalized[VALUE] = field == FIELD_NAMES['email'] ? value.downcase : value.squish
    normalized
  end

  def self.done_summary(output)
    "#{output['field'] == 'email' ? 'e-mail' : 'nome'} do contato atualizado"
  end

  def description
    DESCRIPTION
  end

  def available?
    fields.any?
  end

  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        FIELD => { 'type' => 'string', 'description' => "Um destes campos, escrito exatamente assim: #{field_names.join(', ')}." },
        VALUE => { 'type' => 'string', 'description' => "O valor, como o cliente escreveu: #{value_hints.join('; ')}." }
      },
      'required' => [FIELD, VALUE],
      'additionalProperties' => false
    }
  end

  private

  def call_tool(arguments)
    field = FIELD_NAMES.key(arguments[FIELD.to_sym].to_s.strip.downcase)
    return invalid_field unless fields.include?(field)

    value = normalized(field, arguments[VALUE.to_sym])
    return invalid_value(field) if value.nil?
    return not_in_conversation(field) unless @by_procedure || @customer_text.includes?(field, value)
    return simulate(field, value) if @simulated

    write(field, value)
  end

  # The value the last simulated update of the field in the session left stands for the contact.
  def simulate(field, value)
    last = last_simulated_output('updated') { |output| output['field'] == field }
    return unchanged(field) if last && last['value'] == value

    Result.new(status: 'updated', message: "#{field_label(field)} atualizado.", details: { field: field, value: value })
  end

  def unchanged(field)
    Result.new(status: 'unchanged', message: "#{field_label(field)} já era esse.", details: { field: field })
  end

  # The value to store, nil when it is out of the format of the field.
  def normalized(field, raw)
    value = raw.is_a?(String) ? raw.strip : ''
    if field == 'email'
      value = value.downcase
      value.match?(Devise.email_regexp) ? value : nil
    else
      value = value.squish
      value.present? && value.length <= NAME_MAX_CHARS ? value : nil
    end
  end

  def write(field, value)
    contact = @conversation.contact.reload
    return unchanged(field) if contact[field] == value
    return email_taken if field == 'email' && other_contact_with_email?(contact, value)

    updated = as_team_bot { contact.update(field => value) }
    return email_taken if contact.errors.of_kind?(:email, :taken)
    return rejected(field, contact) unless updated

    Result.new(status: 'updated', message: "#{field_label(field)} atualizado.", details: { field: field, value: value })
  rescue ActiveRecord::RecordNotUnique
    email_taken
  end

  # Contact stores the e-mail in lowercase (Contact#prepare_email_attribute).
  def other_contact_with_email?(contact, email)
    @run.account.contacts.where(email: email).where.not(id: contact.id).exists?
  end

  def not_in_conversation(field)
    Result.new(
      status: 'not_in_conversation',
      message: "O cliente não escreveu esse valor de #{FIELD_NAMES.fetch(field)} na conversa: nada foi gravado. Não invente; " \
               'grave só o que o cliente escreveu e, se ainda não tem o dado, pergunte ao cliente.',
      details: { field: field }
    )
  end

  def email_taken
    Result.new(
      status: 'email_taken',
      message: 'Este e-mail já está cadastrado em outro contato: nada foi gravado. Siga o atendimento normalmente.',
      details: { field: 'email' }
    )
  end

  def rejected(field, contact)
    Result.new(
      status: 'rejected',
      message: "O cadastro recusou o valor de #{FIELD_NAMES.fetch(field)}: nada foi gravado.",
      details: { field: field, errors: contact.errors.attribute_names.map(&:to_s) }
    )
  end

  def invalid_field
    Result.new(status: 'invalid', message: "Campo inválido: nada foi gravado. Use um destes, escrito exatamente assim: #{field_names.join(', ')}.")
  end

  def invalid_value(field)
    Result.new(
      status: 'invalid_value',
      message: "Valor inválido para #{FIELD_NAMES.fetch(field)}: nada foi gravado. Formato esperado: #{value_hint(field)}.",
      details: { field: field }
    )
  end

  def field_label(field)
    field == 'email' ? 'E-mail' : 'Nome'
  end

  def value_hint(field)
    field == 'email' ? 'um endereço de e-mail (ex.: nome@exemplo.com)' : "um nome de até #{NAME_MAX_CHARS} caracteres"
  end

  def value_hints
    fields.map { |field| "para #{FIELD_NAMES.fetch(field)}, #{value_hint(field)}" }
  end

  # The fields of the version update_contact knows, in its order.
  def fields
    @config.contact_fields & AutomatoAgents::AgentTools::CONTACT_FIELDS
  end

  def field_names
    fields.map { |field| FIELD_NAMES.fetch(field) }
  end
end
