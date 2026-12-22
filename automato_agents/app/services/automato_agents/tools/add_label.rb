# Applies to the conversation one of the labels chosen in the version (AgentTools#labels) that the
# account still has (a label deleted or renamed since the version was saved is left out), keeping
# the ones it has, through the Chatwoot model API (Labelable#add_labels, as ActionService#add_label
# does). A label the conversation already has is not added again. A name out of the list applies
# nothing, and the model is told which names are valid, so it can try again within the tool rounds
# of the turn (Agents::Execution::MAX_TOOL_ROUNDS). Without any label left, the tool is not offered.
class AutomatoAgents::Tools::AddLabel < AutomatoAgents::Tools::Base
  NAME = 'aplicar_etiqueta'.freeze
  ARGUMENT = 'etiqueta'.freeze
  DESCRIPTION = 'Aplica uma etiqueta na conversa, para a equipe saber do que ela trata. A etiqueta não aparece para o cliente.'.freeze
  INSTRUCTION = "- #{NAME}: assim que souber o motivo do contato, aplique a etiqueta que corresponde a ele, uma vez por motivo. " \
                'Não diga ao cliente que aplicou uma etiqueta.'.freeze

  def description
    DESCRIPTION
  end

  def available?
    labels.any?
  end

  # The allowed labels go in the parameter description; the tool checks the value in code.
  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        ARGUMENT => { 'type' => 'string', 'description' => "Uma destas etiquetas, escrita exatamente assim: #{allowed_list}." }
      },
      'required' => [ARGUMENT],
      'additionalProperties' => false
    }
  end

  private

  # Label titles are lowercase in Chatwoot (Label), so the name of the model is compared in lowercase.
  def call_tool(arguments)
    label = arguments[ARGUMENT.to_sym].to_s.strip.downcase
    return invalid_label unless labels.include?(label)
    return already_present(label) if !@simulated && @conversation.reload.label_list.include?(label)

    @conversation.add_labels([label]) unless @simulated
    Result.new(status: 'applied', message: "Etiqueta \"#{label}\" aplicada.", details: { label: label })
  end

  def invalid_label
    Result.new(status: 'invalid', message: "Etiqueta inválida: nada foi aplicado. Use uma destas, escrita exatamente assim: #{allowed_list}.")
  end

  def already_present(label)
    Result.new(status: 'already_present', message: "A conversa já tem a etiqueta \"#{label}\".", details: { label: label })
  end

  # The labels of the version the account still has, in the order of the version; read once per turn.
  def labels
    @labels ||= @config.labels & @run.account.labels.where(title: @config.labels).pluck(:title)
  end

  def allowed_list
    labels.join(', ')
  end
end
