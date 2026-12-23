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
    expect(chat_messages(requests[1]).last.last).to include('Nada foi registrado (tentativa 1 de 2, resta 1)')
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
    expect(procedure_state['fields'].transform_values { |field| field['value'] }.compact).to eq('email' => 'ana@exemplo.com', 'motivo' => 'acesso')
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

  it 'records an optional field given in the same response as the last required one, which goes into the note' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana@exemplo.com', 'motivo' => 'acesso', 'resumo' => 'Não consegue acessar o curso.', 'produto' => 'Curso X')
    )

    deliver('ana@exemplo.com, não consigo acessar o Curso X')
    run_scheduled_turns

    expect(requests.size).to eq(1)
    expect(tool_summaries(AutomatoAgents::Run.sole).first(4)).to eq(
      ['Field "email": valid', 'Field "motivo": valid', 'Field "resumo": valid', 'Field "produto": valid']
    )
    expect(conversation.messages.where(private: true).sole.content).to include('Produto: Curso X')
    expect(procedure_state).to include('status' => 'completed')
  end

  it 'counts one attempt for an invalid value the model records again in the turn, answering it the same' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana@gmail'), record('email' => 'ana@gmail'), answer('Acho que faltou uma parte do e-mail. Pode mandar de novo?'),
      record('email' => 'ana@gmail.com'), answer('Obrigada! Qual é o motivo do seu contato?')
    )

    deliver('meu email é ana@gmail')
    run_scheduled_turns
    deliver('ana@gmail.com')
    run_scheduled_turns

    first_run, second_run = AutomatoAgents::Run.order(:id).to_a
    expect(tool_summaries(first_run))
      .to eq(['Field "email": invalid (1/2)', 'Field "email": invalid (1/2) (field already tried in this turn, no new attempt)'])
    # the repeated refusal is a loop: the final answer, after the model is told to ask the customer
    expect(chat_messages(requests[2])[-2].last).to include('o campo já teve uma tentativa neste turno', 'Pergunte ao cliente')
    expect(tool_summaries(second_run)).to eq(['Field "email": valid'])
    expect(procedure_state['fields']['email']).to include('status' => 'valid', 'value' => 'ana@gmail.com', 'attempts' => 1)
  end

  # seen in production (playground #10, turn #55): the model recorded the e-mail as not informed six
  # times in a row before answering, a value the customer never wrote
  it 'records no value the customer did not write, ending the rounds that do nothing new' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'nao_informado'), record('email' => 'nao_informado@exemplo.com'), answer('Olá! Qual é o e-mail que você usou na compra?')
    )

    deliver('Oi, boa noite')
    run_scheduled_turns

    run = AutomatoAgents::Run.sole
    expect(requests.size).to eq(3)
    expect(tool_summaries(run)).to eq(['Field "email": a value the customer did not write, nothing done'] * 2)
    expect(chat_messages(requests[1]).last.last).to include('O cliente não escreveu esse valor de "email"', 'Não invente', 'pergunte ao cliente')
    expect(run.steps.find_by!(kind: 'tool_rounds_limit').output['reason']).to eq('no_progress')
    expect(conversation.reload).to have_attributes(status: 'pending', label_list: [])
    expect(AutomatoAgents::ConversationState.find_by(conversation_id: conversation.id).procedure_state.to_h).to eq({})
  end

  # seen in production (playground #10, turn #56, and #11): asked the e-mail once, the customer told
  # the reason instead, and the model recorded the e-mail as not informed, which completed the procedure
  it 'records nothing for a field the customer did not answer, instead of completing without it' do
    stub_request(:post, completions_url).to_return(
      answer('Olá! Qual é o e-mail que você usou na compra?'),
      record('motivo' => 'acesso', 'resumo' => 'não consigo acessar o curso', 'email' => 'nao_informado'),
      answer('Entendi! Para eu localizar sua compra, qual é o e-mail que você usou?')
    )

    deliver('Oi, boa noite')
    run_scheduled_turns
    deliver('não consigo acessar o curso')
    run_scheduled_turns

    run = AutomatoAgents::Run.order(:id).last
    expect(tool_summaries(run)).to eq(
      ['Field "motivo": valid', 'Field "resumo": valid', 'Field "email": a value the customer did not write, nothing done']
    )
    expect(run.steps.where(kind: 'handoff')).to be_empty
    expect(procedure_state).to include('status' => 'active')
    expect(procedure_state['fields']).not_to have_key('email')
    expect(bot_replies.last).to eq('Entendi! Para eu localizar sua compra, qual é o e-mail que você usou?')
  end

  # seen in production (playground #11): the customer wrote a wrong e-mail, or that they do not know
  # it, and the model recorded it as not informed without the customer's words
  it "records the customer's own words, which count an attempt each turn until the field is not informed" do
    stub_request(:post, completions_url).to_return(
      record('email' => 'carla@gmail'), answer('Acho que faltou uma parte do e-mail. Pode conferir?'),
      record('email' => 'não sei'), answer('Tudo bem! Qual é o motivo do seu contato?')
    )

    deliver('é carla@gmail')
    run_scheduled_turns
    deliver('não sei')
    run_scheduled_turns

    expect(AutomatoAgents::Run.order(:id).map { |run| tool_summaries(run) })
      .to eq([['Field "email": invalid (1/2)'], ['Field "email": not informed']])
    expect(procedure_state['fields']).to eq('email' => { 'status' => 'not_informed', 'attempts' => 2 })
  end

  it 'takes a value the customer wrote in an earlier message' do
    stub_request(:post, completions_url).to_return(
      answer('Olá! Qual é o motivo do seu contato?'),
      record('email' => 'ana@exemplo.com', 'motivo' => 'acesso'), answer('Entendi. Me conta em poucas palavras o que aconteceu?')
    )

    deliver('Oi, meu e-mail é Ana@Exemplo.com')
    run_scheduled_turns
    deliver('é sobre acesso')
    run_scheduled_turns

    expect(tool_summaries(AutomatoAgents::Run.order(:id).last)).to eq(['Field "email": valid', 'Field "motivo": valid'])
    expect(procedure_state.dig('fields', 'email')).to eq('status' => 'valid', 'value' => 'ana@exemplo.com')
  end

  it 'takes an e-mail the customer wrote before the history the model gets, but not one only in the summary' do
    AutomatoAgents::AccountSetting.find_by!(account: account).update!(history_messages_limit: 2)
    old_messages = ['meu e-mail é Ana@Exemplo.com', 'É sobre acesso'].map do |content|
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, content: content)
    end
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing, sender: agent_bot,
                     content: 'Entendi! Posso seguir?',
                     content_attributes: AutomatoAgents::Chatwoot::ReplyMarker.content_attributes(run_id: 0, answered_through: old_messages.last.id))
    # the customer messages are already in the summary, which also has an e-mail the customer never wrote
    AutomatoAgents::ConversationState.for(conversation).update!(
      summary: 'A cliente informou o e-mail ana@exemplo.com e o e-mail do marido, joao@exemplo.com.',
      summarized_through_message_id: old_messages.last.id
    )
    stub_request(:post, completions_url).to_return(
      record('email' => 'joao@exemplo.com'), record('email' => 'ana@exemplo.com'), answer('Obrigada! Me conta o que aconteceu?')
    )

    deliver('Pode seguir')
    run_scheduled_turns

    expect(chat_messages(requests.first).drop(1).map(&:last).join).not_to include('Ana@Exemplo.com')
    expect(tool_summaries(AutomatoAgents::Run.sole))
      .to eq(['Field "email": a value the customer did not write, nothing done', 'Field "email": valid'])
    expect(procedure_state.dig('fields', 'email')).to eq('status' => 'valid', 'value' => 'ana@exemplo.com')
  end

  context 'with a procedure that asks a CPF and a phone number' do
    let(:procedures) do
      [{
        'key' => 'cadastro', 'name' => 'Cadastro', 'start' => 'Sempre',
        'fields' => [
          { 'key' => 'cpf', 'label' => 'CPF', 'question' => 'Qual é o seu CPF?', 'type' => 'cpf' },
          { 'key' => 'telefone', 'label' => 'Telefone', 'question' => 'Qual é o seu telefone?', 'type' => 'phone' }
        ],
        'on_complete' => { 'handoff' => { 'message' => 'Obrigada, anotei!', 'destination' => { 'type' => 'none' } } }
      }]
    end

    it 'takes the numbers the customer wrote formatted, by their digits, and no other' do
      stub_request(:post, completions_url).to_return(
        record('cpf' => '12345678909', 'telefone' => '11 91234-5678'), record('telefone' => '+55 11 98765-4321')
      )

      deliver('meu CPF é 123.456.789-09 e meu celular (11) 98765-4321')
      run_scheduled_turns

      expect(tool_summaries(AutomatoAgents::Run.sole)).to eq(
        ['Field "cpf": valid', 'Field "telefone": a value the customer did not write, nothing done', 'Field "telefone": valid']
      )
      expect(procedure_state).to include('status' => 'completed')
      expect(procedure_state['fields'].transform_values { |field| field['value'] })
        .to eq('cpf' => '123.456.789-09', 'telefone' => '+5511987654321')
      expect(bot_replies).to eq(['Obrigada, anotei!'])
    end
  end

  # the review: two refusals of the e-mail in one turn (any values) left it not informed after one
  # reply of the customer
  # each response: the [field, value] of its calls
  {
    'in the same response' => [[%w[email ana@], ['email', 'não sei']]],
    'in the next response' => [[%w[email ana@]], [['email', 'não sei']]],
    'with a blank value' => [[['email', 'não sei']], [['email', '']]]
  }.each do |description, responses|
    it "counts one attempt of a field per turn, whatever the refusals #{description}" do
      stub_request(:post, completions_url).to_return(answer('Qual é o e-mail que você usou na compra?'), *responses.map { |calls| record(calls) },
                                                     answer('Pode conferir o e-mail, por favor?'))

      deliver('Oi')
      run_scheduled_turns
      deliver('ana@, não sei o resto')
      run_scheduled_turns

      expect(procedure_state['fields']['email']).to eq('attempts' => 1)
      expect(procedure_state).not_to include('status' => 'completed')
      expect(AutomatoAgents::Run.order(:id).last.steps.where(kind: 'handoff')).to be_empty
    end
  end

  it 'records a parallel response mixing a refusal repeated in the turn with a valid field, and goes on' do
    stub_request(:post, completions_url).to_return(
      answer('Qual é o e-mail que você usou na compra?'),
      record('email' => 'ana@'), record('email' => 'não sei', 'motivo' => 'acesso'),
      answer('Entendi. Pode conferir o e-mail?')
    )

    deliver('Oi')
    run_scheduled_turns
    deliver('ana@, não sei o resto, é sobre acesso')
    run_scheduled_turns

    run = AutomatoAgents::Run.order(:id).last
    expect(tool_summaries(run)).to eq(
      ['Field "email": invalid (1/2)', 'Field "email": invalid (1/2) (field already tried in this turn, no new attempt)',
       'Field "motivo": valid']
    )
    expect(run.steps.where(kind: 'tool_rounds_limit')).to be_empty
    expect(bot_replies.last).to eq('Entendi. Pode conferir o e-mail?')
  end

  it 'keeps a summary over the limit of its field cut there, without asking the customer again, and tells the model' do
    long_summary = "Não consigo acessar o curso desde ontem #{'e já tentei de tudo ' * 20}".strip
    stub_request(:post, completions_url).to_return(record('resumo' => long_summary), answer('Entendi! Qual é o e-mail que você usou na compra?'))

    deliver(long_summary)
    run_scheduled_turns

    expect(tool_summaries(AutomatoAgents::Run.sole)).to eq(['Field "resumo": valid (text cut at the field limit)'])
    expect(chat_messages(requests[1]).last.last).to include('passava de 300 caracteres e foi cortado nesse limite')
    stored = procedure_state.dig('fields', 'resumo', 'value')
    expect(stored).to eq("#{long_summary.squish.first(299)}…")
  end

  it 'completes the procedure when its last field was recorded on the last tool round, with no final answer' do
    # one call per response, each one doing something: a field recorded or an attempt counted
    one_per_response = [
      { 'produto' => 'Curso X' }, { 'email' => 'ana' }, { 'motivo' => 'xyz' }, { 'resumo' => 'Sem acesso.' }, { 'motivo' => 'acesso' },
      { 'email' => 'ana@exemplo.com' }
    ]
    stub_request(:post, completions_url).to_return(*one_per_response.map { |fields| record(fields) })

    deliver('ana@exemplo.com, não consigo acessar')
    run_scheduled_turns

    expect(requests.size).to eq(1 + AutomatoAgents::Agents::Execution::MAX_TOOL_ROUNDS)
    run = AutomatoAgents::Run.sole
    expect(run).to have_attributes(status: 'succeeded', error_class: nil)
    expect(run.steps.where(kind: 'tool_rounds_limit')).to be_empty
    expect(run.steps.find_by!(kind: 'handoff').name).to eq('procedure_completed')
    expect(bot_replies).to eq([forward_message])
    expect(procedure_state).to include('status' => 'completed')
  end

  it 'completes the procedure when the tool rounds deadline passed after the call that completed it' do
    stub_request(:post, completions_url).to_return(
      record('email' => 'ana@exemplo.com', 'motivo' => 'acesso', 'resumo' => 'Sem acesso.', 'produto' => 'Curso X')
    )
    calls = 0
    # the third call ends past the deadline, so the fourth one does not run
    allow(AutomatoAgents::Tools::Registry).to receive(:for).and_wrap_original do |registry_for, *arguments, **options|
      registry_for.call(*arguments, **options).each do |tool|
        allow(tool).to receive(:perform).and_wrap_original do |perform, *perform_arguments, **perform_options|
          calls += 1
          perform.call(*perform_arguments, **perform_options).tap do
            travel((AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE + 1).seconds) if calls == 3
          end
        end
      end
    end

    deliver('ana@exemplo.com, não consigo acessar o Curso X')
    run_scheduled_turns

    expect(requests.size).to eq(1)
    run = AutomatoAgents::Run.sole
    expect(run).to have_attributes(status: 'succeeded', error_class: nil)
    expect(tool_summaries(run).first(4)).to eq(
      ['Field "email": valid', 'Field "motivo": valid', 'Field "resumo": valid', 'Apply label "acesso": applied (procedure completion)']
    )
    expect(run.steps.where(kind: 'tool_rounds_limit')).to be_empty
    expect(bot_replies).to eq([forward_message])
    expect(procedure_state).to include('status' => 'completed')
  end

  it 'completes on the job delivered again a procedure whose turn stopped before its actions, without the agent' do
    stub_request(:post, completions_url).to_return(record('email' => 'ana@exemplo.com', 'motivo' => 'acesso', 'resumo' => 'Sem acesso.'))
    # a deploy stops the worker right after the last field
    allow(AutomatoAgents::Procedures::Completion).to receive(:new).and_raise(Sidekiq::Shutdown)

    deliver('ana@exemplo.com, não consigo acessar')
    expect { run_scheduled_turns }.to raise_error(Sidekiq::Shutdown)
    expect(procedure_state).to include('status' => 'active', 'fields' => include('email', 'motivo', 'resumo'))

    allow(AutomatoAgents::Procedures::Completion).to receive(:new).and_call_original
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') { described_class.new(conversation.reload).perform }

    expect(AutomatoAgents::Run.order(:id).map { |run| [run.status, run.error_class] }).to eq([%w[failed Sidekiq::Shutdown], ['succeeded', nil]])
    # no model call: the steps of the completion only
    expect(AutomatoAgents::Run.order(:id).last.steps.map(&:kind)).to eq((%w[tool_call] * 3) + %w[message_sent handoff])
    expect(conversation.reload).to have_attributes(label_list: ['acesso'], status: 'open', team_id: chatwoot_team.id)
    expect(bot_replies).to eq([forward_message])
    expect(procedure_state).to include('status' => 'completed')
  end

  context 'with the private note on in the version' do
    let(:version) { create(:automato_agents_agent_version, team: team, procedures: procedures, tools: { 'private_note' => { 'enabled' => true } }) }

    it 'gives the model no note tool while the procedure is open, only after it is completed' do
      stub_request(:post, completions_url).to_return(answer('Olá! Qual é o e-mail que você usou na compra?'), answer('Oi!'))

      deliver('Oi')
      run_scheduled_turns
      AutomatoAgents::ConversationState.for(conversation).update!(procedure_state: { 'key' => 'filtro_inicial', 'status' => 'completed' })
      deliver('Oi de novo')
      run_scheduled_turns

      tool_names = requests.map { |request| JSON.parse(request.body)['tools'].map { |tool| tool.dig('function', 'name') } }
      expect(tool_names).to eq([['registrar_campo'], ['escrever_nota_interna']])
      expect(instructions(requests.first)).not_to include(AutomatoAgents::Tools::PrivateNote::INSTRUCTION)
    end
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
