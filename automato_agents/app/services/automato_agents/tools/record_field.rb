# Records the value the customer gave for a field of the form procedure of the version
# (AutomatoAgents::Procedure), checked in code by the field type (Procedures::Progress#record). A
# valid value is kept; an invalid one counts an attempt, and the model is told why and how many are
# left, so it asks again; past the attempts of the field it is not informed and the procedure goes
# on. Each answer tells the model what is still missing and the next suggested question, as its
# instructions were built before the call. The model may record several fields in one response
# (parallel tool calls), e.g. all the ones of the first message.
#
# In the playground the call is simulated like the other tools (nothing in the CRM), but the
# progress of the session is kept, so the test goes on as the conversation would. Once every
# required field is done the procedure is completed: the round guard stops the run before another
# request (Agents::RoundGuard) and the code completes the turn (Procedures::Completion and the
# procedure handoff). Offered only while the procedure of the version is open.
#
# The values (an e-mail, a CPF) are in the tool_call step input, like the arguments of the other
# tools.
class AutomatoAgents::Tools::RecordField < AutomatoAgents::Tools::Base
  NAME = 'registrar_campo'.freeze
  FIELD = 'campo'.freeze
  VALUE = 'valor'.freeze
  DESCRIPTION = 'Registra o valor que o cliente informou para um campo do procedimento. O valor é conferido pela plataforma.'.freeze
  INSTRUCTION = "- #{NAME}: registre cada campo do procedimento assim que o cliente o informar (veja a seção Procedimento).".freeze

  attr_reader :progress

  # progress: the Procedures::Progress of the turn.
  def initialize(progress:, **)
    super(**)
    @progress = progress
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
    outcome = @progress.record(arguments[FIELD.to_sym].to_s.strip, arguments[VALUE.to_sym])
    details = { field: outcome.field&.key }
    if outcome.attempts
      details[:attempts] = outcome.attempts
      details[:max_attempts] = outcome.field.max_attempts
    end
    details[:completed] = true if @progress.completed_in_turn?
    Result.new(status: outcome.status, message: message(outcome), details: details.compact)
  end

  def message(outcome)
    return completed_message if @progress.completed_in_turn?

    case outcome.status
    when 'unknown_field' then "Campo inexistente: nada foi registrado. Use um destes, escrito exatamente assim: #{field_keys}."
    when 'already_recorded' then "O campo \"#{outcome.field.key}\" já está registrado. #{next_step}"
    when 'procedure_completed' then 'O procedimento já foi concluído: nada foi registrado.'
    else "#{field_message(outcome)} #{next_step}"
    end
  end

  def field_message(outcome)
    key = outcome.field.key
    case outcome.status
    when 'valid' then "Campo \"#{key}\" registrado."
    when 'retry'
      "Valor inválido para \"#{key}\": #{outcome.reason}. Nada foi registrado (tentativa #{outcome.attempts} de " \
      "#{outcome.field.max_attempts}). Peça de novo ao cliente, com gentileza, sem falar em validação."
    else "O campo \"#{key}\" ficou como não informado. Siga para o próximo, sem insistir."
    end
  end

  def completed_message
    'Todos os campos foram registrados: a plataforma conclui o atendimento agora. Não chame mais ferramentas.'
  end

  # What is missing now and the question to ask next.
  def next_step
    field = @progress.next_field
    return 'Os campos obrigatórios já foram registrados.' if field.nil?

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
      "Se o cliente disser que não sabe ou não quer informar o campo, use #{AutomatoAgents::Procedures::Progress::NOT_INFORMED_VALUE}."
  end
end
