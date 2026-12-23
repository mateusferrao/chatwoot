require 'rails_helper'

# The form procedure of the version in a conversation turn (AutomatoAgents::Turn), with the
# reference configuration of the README (the initial filter) and the model simulated with WebMock.
RSpec.describe AutomatoAgents::Turn do
  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:agent_bot) { team.reload.agent_bot }
  let(:contact) { create(:contact, account: account, name: 'Ana Souza') }
  let(:conversation) do
    contact_inbox = create(:contact_inbox, inbox: inbox, contact: contact)
    create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox).reload
  end
  let(:chatwoot_team) { create(:team, account: account, name: 'Diana') }
  let(:completions_url) { 'https://openrouter.ai/api/v1/chat/completions' }
  let(:forward_message) { 'Obrigada, anotei tudo! Já passei seu atendimento para a nossa equipe, que vai continuar por aqui.' }
  let(:procedures) do
    data = JSON.parse(Rails.root.join('docs/fork/agentes/exemplos/filtro-inicial-bettina.json').read)
    data.first['on_complete']['handoff']['destination'] = { 'type' => 'team', 'id' => chatwoot_team.id }
    data
  end
  let(:version) { create(:automato_agents_agent_version, team: team, procedures: procedures) }

  before do
    create(:automato_agents_team_inbox, team: team, inbox: inbox)
    create(:automato_agents_account_setting, account: account, enabled: true)
    team.update!(enabled: true)
    %w[acesso pagamento cancelamento conteudo compra].each { |title| create(:label, account: account, title: title) }
    version
  end

  after do
    Redis::Alfred.delete(AutomatoAgents::TurnScheduler.token_key(conversation.id))
  end

  def deliver(content)
    perform_enqueued_jobs(only: EventDispatcherJob) do
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, content: content)
    end
  end

  def run_scheduled_turns
    with_modified_env AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key' do
      perform_enqueued_jobs(only: AutomatoAgents::TurnJob)
    end
  end

  def completion(message)
    body = {
      id: 'gen-1', object: 'chat.completion', model: 'google/gemini-3.1-flash-lite',
      choices: [{ index: 0, finish_reason: message[:tool_calls] ? 'tool_calls' : 'stop', message: { role: 'assistant' }.merge(message) }],
      usage: { prompt_tokens: 40, completion_tokens: 12, total_tokens: 52, cost: 0.0001 }
    }
    { status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  # A response that records the given fields (one parallel call each).
  def record(fields)
    calls = fields.map do |field, value|
      arguments = { campo: field, valor: value }.to_json
      { id: "call_#{SecureRandom.hex(4)}", type: 'function', function: { name: 'registrar_campo', arguments: arguments } }
    end
    completion(content: nil, tool_calls: calls)
  end

  def answer(text, handoff = 'nenhuma')
    completion(content: { resposta: text, passagem: handoff }.to_json)
  end

  def requests
    WebMock::RequestRegistry.instance.requested_signatures.hash.flat_map { |signature, count| [signature] * count }
                            .select { |signature| signature.uri == WebMock::Util::URI.normalize_uri(completions_url) }
  end

  def chat_messages(request)
    JSON.parse(request.body)['messages'].map { |message| [message['role'], message['content'].to_s] }
  end

  def instructions(request)
    chat_messages(request).first.last
  end

  def bot_replies
    conversation.messages.outgoing.where(sender: agent_bot, private: false).order(:id).pluck(:content)
  end

  def procedure_state
    AutomatoAgents::ConversationState.find_by!(conversation_id: conversation.id).procedure_state
  end

  def tool_summaries(run)
    run.steps.where(kind: 'tool_call').order(:position).map { |step| AutomatoAgents::RunStepsField.tool_call_summary(step) }
  end

  describe 'a customer who gives everything in the first message' do
    before do
      stub_request(:post, completions_url).to_return(
        record('email' => 'Ana@Exemplo.com', 'motivo' => 'cancelamento', 'resumo' => 'Comprou o curso errado e quer o reembolso.')
      )
      deliver('Oi! Meu e-mail de compra é Ana@Exemplo.com, comprei o curso errado e quero cancelar e pedir o reembolso.')
      run_scheduled_turns
    end

    it 'records the fields in one round and completes without another request, with the actions done by the code' do
      expect(requests.size).to eq(1)
      tools = JSON.parse(requests.sole.body)['tools'].map { |tool| tool.dig('function', 'name') }
      expect(tools).to eq(['registrar_campo'])
      expect(instructions(requests.sole)).to include(
        AutomatoAgents::Procedures::Instructions::RULES, "<procedimento>\nAinda não começou.",
        'Próxima pergunta sugerida: "Qual é o e-mail que você usou na compra?"'
      )
      run = AutomatoAgents::Run.sole
      expect(run).to have_attributes(status: 'succeeded', error_class: nil)
      expect(run.steps.map(&:kind)).to eq(%w[llm_call] + (%w[tool_call] * 7) + %w[message_sent handoff])
      expect(tool_summaries(run)).to eq(
        ['Field "email": valid', 'Field "motivo": valid', 'Field "resumo": valid',
         'Apply label "cancelamento": applied (procedure completion)', 'Write private note: written (procedure completion)',
         'Set priority "high": set (procedure completion)', 'Update contact "email": updated (procedure completion)']
      )
    end

    it 'applies the label, the note, the priority and the e-mail, and hands off with the forward message to the destination' do
      conversation.reload
      first_contact = conversation.created_at.in_time_zone('America/Sao_Paulo').strftime('%d/%m/%Y %H:%M')
      expect(conversation.label_list).to eq(['cancelamento'])
      expect(conversation.messages.where(private: true).sole).to have_attributes(
        sender: agent_bot,
        content: "Nome: Ana Souza\nE-mail de compra: ana@exemplo.com\nMotivo: Cancelamento ou reembolso\nProduto: não soube informar\n" \
                 "Resumo: Comprou o curso errado e quer o reembolso.\nPrimeiro contato em: #{first_contact}"
      )
      expect(conversation).to have_attributes(priority: 'high', status: 'open', team_id: chatwoot_team.id, assignee_agent_bot_id: nil)
      expect(contact.reload.email).to eq('ana@exemplo.com')
      expect(bot_replies).to eq([forward_message])
      expect(AutomatoAgents::Run.sole.steps.find_by!(kind: 'handoff')).to have_attributes(
        name: 'procedure_completed',
        output: include('rule' => 'procedure_completed', 'message' => forward_message, 'destination_applied' => true,
                        'destination' => { 'type' => 'team', 'id' => chatwoot_team.id })
      )
      expect(procedure_state).to include('key' => 'filtro_inicial', 'status' => 'completed')
    end
  end

  it 'leaves the e-mail not informed after two invalid values and goes on with the next field' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana'), answer('Acho que faltou uma parte do e-mail. Pode mandar de novo?'),
      record('email' => 'ana@'), answer('Tudo bem! Qual é o motivo do seu contato?')
    )

    deliver('meu email é ana')
    run_scheduled_turns
    deliver('ana@')
    run_scheduled_turns

    expect(AutomatoAgents::Run.order(:id).map { |run| tool_summaries(run) })
      .to eq([['Field "email": invalid (1/2)'], ['Field "email": not informed']])
    expect(chat_messages(requests[1]).last.last).to include('Nada foi registrado (tentativa 1 de 2)')
    expect(chat_messages(requests[3]).last.last).to include('ficou como não informado', 'Faltam: motivo, resumo')
    expect(instructions(requests[2])).to include("Em andamento.\nFaltam, na ordem:\n- email (E-mail de compra)")
    expect(procedure_state['fields']).to eq('email' => { 'status' => 'not_informed', 'attempts' => 2 })
    expect(bot_replies).to eq(['Acho que faltou uma parte do e-mail. Pode mandar de novo?', 'Tudo bem! Qual é o motivo do seu contato?'])
    expect(conversation.reload.status).to eq('pending')
  end

  it 'keeps the procedure when the customer changes the subject in the middle' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana@exemplo.com'), answer('Obrigada! Qual é o motivo do seu contato?'),
      answer('Temos sim! E sobre o seu contato, qual é o motivo?'),
      record('motivo' => 'acesso'), answer('Entendi. Me conta em poucas palavras o que aconteceu?')
    )

    deliver('ana@exemplo.com')
    run_scheduled_turns
    deliver('Vocês têm curso de espanhol?')
    run_scheduled_turns
    deliver('É sobre acesso')
    run_scheduled_turns

    expect(instructions(requests[2])).to include("Já registrados:\n- email (E-mail de compra): ana@exemplo.com")
    expect(instructions(requests[3])).to include("Já registrados:\n- email (E-mail de compra): ana@exemplo.com")
    expect(procedure_state).to include('status' => 'active')
    expect(procedure_state['fields'].transform_values { |field| field['value'] }).to eq('email' => 'ana@exemplo.com', 'motivo' => 'acesso')
    expect(AutomatoAgents::Run.order(:id).map(&:status)).to eq(%w[succeeded succeeded succeeded])
  end

  it 'hands off by the request for a person in the middle, keeping the procedure as it is' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana@exemplo.com'), answer('Obrigada! Qual é o motivo do seu contato?'),
      answer('Claro!', 'pedido_humano')
    )

    deliver('ana@exemplo.com')
    run_scheduled_turns
    deliver('Quero falar com um atendente')
    run_scheduled_turns

    expect(AutomatoAgents::Run.order(:id).last.steps.find_by!(kind: 'handoff').name).to eq('human_request')
    expect(bot_replies.last).to eq(AutomatoAgents::HandoffRules::DEFAULT_HUMAN_REQUEST_MESSAGE)
    expect(conversation.reload).to have_attributes(status: 'open', label_list: [], priority: nil)
    expect(conversation.messages.where(private: true)).to be_empty
    expect(procedure_state).to include('status' => 'active', 'fields' => { 'email' => { 'status' => 'valid', 'value' => 'ana@exemplo.com' } })
  end

  it 'gives no procedure tool nor block once the procedure is completed in the conversation' do
    AutomatoAgents::ConversationState.for(conversation).update!(procedure_state: { 'key' => 'filtro_inicial', 'status' => 'completed' })
    stub_request(:post, completions_url).to_return(answer('Oi!'))

    deliver('Oi')
    run_scheduled_turns

    expect(JSON.parse(requests.sole.body)).not_to have_key('tools')
    expect(instructions(requests.sole)).not_to include('<procedimento>')
  end

  context 'with a version without a procedure' do
    let(:version) { create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } }) }

    it 'offers only the actions of the version, without the procedure' do
      stub_request(:post, completions_url).to_return(answer('Oi!'))

      deliver('Oi')
      run_scheduled_turns

      expect(JSON.parse(requests.sole.body)['tools'].map { |tool| tool.dig('function', 'name') }).to eq(['aplicar_etiqueta'])
      expect(instructions(requests.sole)).not_to include('<procedimento>', 'registrar_campo')
      expect(AutomatoAgents::ConversationState.find_by(conversation_id: conversation.id)&.procedure_state.to_h).to eq({})
    end
  end
end
