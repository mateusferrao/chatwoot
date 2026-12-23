# Sets the priority of the conversation to one of the priorities chosen in the version
# (AgentTools#priorities), as the team bot, so Chatwoot records the change as the bot's. The model
# gives the Chatwoot value itself (urgent, high, medium, low), each listed with its pt-BR name. A
# value out of the list sets nothing, and the model is told which values are valid, so it can try
# again within the tool rounds of the turn.
class AutomatoAgents::Tools::SetPriority < AutomatoAgents::Tools::Base
  NAME = 'definir_prioridade'.freeze
  ARGUMENT = 'prioridade'.freeze
  LABELS = { 'low' => 'baixa', 'medium' => 'média', 'high' => 'alta', 'urgent' => 'urgente' }.freeze
  DESCRIPTION = 'Define a prioridade da conversa, para a equipe. O cliente não vê a prioridade.'.freeze
  INSTRUCTION = "- #{NAME}: defina a prioridade da conversa quando as instruções pedirem. " \
                'Não diga ao cliente que definiu uma prioridade.'.freeze

  # The value of the priority in lowercase.
  def self.normalized_arguments(arguments)
    normalized = super
    normalized[ARGUMENT] = normalized[ARGUMENT].downcase if normalized[ARGUMENT].is_a?(String)
    normalized
  end

  def self.done_summary(output)
    "prioridade #{output['priority']}"
  end

  def description
    DESCRIPTION
  end

  def available?
    priorities.any?
  end

  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        ARGUMENT => { 'type' => 'string', 'description' => "Um destes valores, escrito exatamente assim: #{allowed_list}." }
      },
      'required' => [ARGUMENT],
      'additionalProperties' => false
    }
  end

  private

  def call_tool(arguments)
    priority = arguments[ARGUMENT.to_sym].to_s.strip.downcase
    return invalid_priority unless priorities.include?(priority)
    return already_present(priority) if current_priority == priority

    as_team_bot { @conversation.update!(priority: priority) } unless @simulated
    Result.new(status: 'set', message: "Prioridade \"#{priority}\" definida.", details: { priority: priority })
  end

  def current_priority
    return last_simulated_output('set') { true }&.fetch('priority') if @simulated

    @conversation.reload.priority
  end

  def invalid_priority
    Result.new(
      status: 'invalid',
      message: "Prioridade inválida: nada foi definido. Use um destes valores, escrito exatamente assim: #{allowed_list}."
    )
  end

  def already_present(priority)
    Result.new(status: 'already_present', message: "A conversa já tem a prioridade \"#{priority}\".", details: { priority: priority })
  end

  # The priorities of the version, lowest first.
  def priorities
    AutomatoAgents::AgentTools::PRIORITIES & @config.priorities
  end

  def allowed_list
    priorities.reverse.map { |priority| "#{priority} (#{LABELS.fetch(priority)})" }.join(', ')
  end
end
