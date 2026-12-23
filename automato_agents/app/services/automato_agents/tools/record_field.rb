# Records the value the customer gave for a field of the form procedure of the version
# (AutomatoAgents::Procedure), checked in code by the field type (Procedures::Progress#record). A
# valid value is kept (a text over the field limit is cut there, and the model is told). An invalid
# one counts an attempt, and so does a field the customer says they do not know or do not have
# (NOT_INFORMED_VALUE, taken only once the customer was asked it): the model is told how many are
# left, so it asks again; another refusal of the field in the turn counts nothing, and the model is
# told to ask the customer first. Past the attempts of the field it is not informed and the procedure goes on. Each
# answer tells the model what is still missing and the next suggested question, as its
# instructions were built before the call. The model may record several fields in one response
# (parallel tool calls), e.g. all the ones of the first message.
#
# In the playground the call is simulated like the other tools (nothing in the CRM), but the
# progress of the session is kept, so the test goes on as the conversation would. Once every
# required field is done the procedure is completing: the other calls of the same response are
# still recorded, then the round guard stops the run before another request (Agents::RoundGuard)
# and the code completes the turn (Procedures::Completion and the procedure handoff). Offered only
# while the procedure of the version is open.
#
# The values (an e-mail, a CPF) are in the tool_call step input, like the arguments of the other
# tools.
class AutomatoAgents::Tools::RecordField < AutomatoAgents::Tools::Base
  NAME = 'registrar_campo'.freeze
  FIELD = 'campo'.freeze
  VALUE = 'valor'.freeze
  DESCRIPTION = 'Registra o valor que o cliente informou para um campo do procedimento. O valor é conferido pela plataforma.'.freeze
  COMPLETED_MESSAGE = 'Todos os campos obrigatórios foram registrados: a plataforma conclui o atendimento agora. ' \
                      'Não chame mais ferramentas.'.freeze
  INSTRUCTION = "- #{NAME}: registre cada campo do procedimento assim que o cliente o informar (veja a seção Procedimento).".freeze

  attr_reader :progress

  # progress: the Procedures::Progress of the turn.
  def initialize(progress:, **)
    super(**)
    @progress = progress
  end

  # The field key in lowercase; NOT_INFORMED_VALUE in any of its spellings as itself.
  def self.normalized_arguments(arguments)
    normalized = super
    normalized[FIELD] = normalized[FIELD].downcase if normalized[FIELD].is_a?(String)
    if AutomatoAgents::Procedures::Progress.not_informed_value?(normalized[VALUE])
      normalized[VALUE] = AutomatoAgents::Procedures::Progress::NOT_INFORMED_VALUE
    end
    normalized
  end

  def self.trace_value(input)
    input.to_h[FIELD].to_s
  end

  def description
    DESCRIPTION
  end

  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        FIELD => { 'type' => 'string', 'description' => "Um destes campos, escrito exatamente assim: #{field_keys}." },
        VALUE => { 'type' => 'string', 'description' => value_description }
      },
      'required' => [FIELD, VALUE],
      'additionalProperties' => false
    }
  end

  private

  def call_tool(arguments)
    outcome = @progress.record(arguments[FIELD.to_sym].to_s.strip.downcase, arguments[VALUE.to_sym])
    Result.new(status: outcome.status, message: message(outcome), details: details(outcome))
  end

  # The marks are only kept when true.
  def details(outcome)
    details = { field: outcome.field&.key, attempts: outcome.attempts }
    details[:max_attempts] = outcome.field.max_attempts if outcome.attempts
    marks = { truncated: outcome.truncated, repeated: outcome.repeated, completed: @progress.completing? }
    details.merge(marks.select { |_mark, value| value }).compact
  end

  def message(outcome)
    return repeated_message(outcome) if outcome.repeated

    case outcome.status
    when 'unknown_field' then "Campo inexistente: nada foi registrado. Use um destes, escrito exatamente assim: #{field_keys}."
    when 'already_recorded' then "O campo \"#{outcome.field.key}\" já está registrado. #{next_step}"
    when 'not_asked'
      "O cliente ainda não foi perguntado sobre \"#{outcome.field.key}\": nada foi registrado. Pergunte ao cliente antes; " \
      "use #{AutomatoAgents::Procedures::Progress::NOT_INFORMED_VALUE} só se ele disser que não sabe ou não quer informar."
    else "#{field_message(outcome)} #{next_step}"
    end
  end

  def field_message(outcome)
    key = outcome.field.key
    case outcome.status
    when 'valid' then outcome.truncated ? truncated_message(outcome.field) : "Campo \"#{key}\" registrado."
    when 'retry'
      "Valor inválido para \"#{key}\": #{outcome.reason}. Nada foi registrado (#{attempts_text(outcome)}). " \
      'Peça de novo ao cliente, com gentileza, sem falar em validação.'
    when 'declined'
      "O cliente não informou \"#{key}\": nada foi registrado (#{attempts_text(outcome)}). Pergunte de novo, com gentileza, " \
      "dizendo por que precisa. Registre #{AutomatoAgents::Procedures::Progress::NOT_INFORMED_VALUE} de novo só se ele " \
      'disser outra vez que não sabe ou não tem.'
    else "O campo \"#{key}\" ficou como não informado. Siga para o próximo, sem insistir."
    end
  end

  def repeated_message(outcome)
    "Nada foi registrado para \"#{outcome.field.key}\": o campo já teve uma tentativa neste turno (#{attempts_text(outcome)}). " \
      'Pergunte ao cliente e espere a resposta dele antes de registrar de novo.'
  end

  def attempts_text(outcome)
    left = outcome.field.max_attempts - outcome.attempts
    "tentativa #{outcome.attempts} de #{outcome.field.max_attempts}, #{left == 1 ? 'resta 1' : "restam #{left}"}"
  end

  def truncated_message(field)
    "Campo \"#{field.key}\" registrado, resumido: o texto passava de #{field.max_chars} caracteres e foi cortado nesse limite. " \
      'Não peça de novo ao cliente.'
  end

  # What is missing now and the question to ask next.
  def next_step
    return COMPLETED_MESSAGE if @progress.completing?

    field = @progress.next_field
    missing = @progress.pending_fields.select(&:required?).map(&:key).join(', ')
    "Faltam: #{missing}. Próxima pergunta sugerida: \"#{field.question}\""
  end

  def field_keys
    @progress.procedure.fields.map(&:key).join(', ')
  end

  def value_description
    hints = @progress.procedure.fields.map do |field|
      "- #{field.key} (#{field.label}): #{AutomatoAgents::Procedures::FieldValue.new(field).format_hint}"
    end
    "O valor, como o cliente informou:\n#{hints.join("\n")}\n" \
      "Use #{AutomatoAgents::Procedures::Progress::NOT_INFORMED_VALUE} só se o cliente, perguntado, disser que não sabe ou não tem o " \
      'dado; se ele só não respondeu, pergunte de novo, sem registrar nada.'
  end
end
