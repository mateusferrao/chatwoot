require 'rails_helper'

RSpec.describe AutomatoAgents::Playground::Turn do
  let(:account) { create(:account) }
  # the playground tests teams before they go live: disabled and without inboxes
  let(:team) { create(:automato_agents_team, account: account) }
  let(:version) { nil }
  let(:session) { create(:automato_agents_playground_session, team: team, agent_version: version) }
  let(:api_key) { 'test-account-openrouter-key' }
  let(:model) { 'google/gemini-3.1-flash-lite' }
  let(:fallback_message) { 'Opa, deu um problema. Já chamo alguém da equipe.' }
  let(:completions_url) { 'https://openrouter.ai/api/v1/chat/completions' }
  let(:agent_reply) { 'Abrimos no sábado, das 8h às 12h.' }
  let(:handoff) { 'nenhuma' }
  let(:response_body) do
    {
      id: 'gen-1', object: 'chat.completion', model: model,
      choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: { resposta: agent_reply, passagem: handoff }.to_json } }],
      usage: { prompt_tokens: 40, completion_tokens: 12, total_tokens: 52, cost: 0.00012345 }
    }
  end
  let!(:completion_stub) do
    stub_request(:post, completions_url).with { |request| !media_request?(request) }
                                        .to_return(status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  before do
    create(:automato_agents_account_setting, account: account, fallback_message: fallback_message)
  end

  def customer_writes(content, *attachments)
    message = session.messages.build(role: 'customer', content: content)
    attachments.each do |file_type, filename, content_type|
      message.attachments.build(file_type: file_type, file: { io: StringIO.new('bytes'), filename: filename, content_type: content_type })
    end
    message.save!
    message
  end

  def run_turn
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: api_key) { described_class.new(session.reload).perform }
  end

  def agent_messages
    session.messages.where(role: 'agent')
  end

  def media_request?(request)
    JSON.parse(request.body)['messages'].last['content'].is_a?(Array)
  end

  def agent_requests
    WebMock::RequestRegistry.instance.requested_signatures.hash.flat_map { |signature, count| [signature] * count }
                            .select { |signature| signature.uri == WebMock::Util::URI.normalize_uri(completions_url) }
                            .reject { |request| media_request?(request) }
  end

  # [role, text] of each message of a request to OpenRouter: the instructions, the history and the input
  def chat_messages_sent(request)
    JSON.parse(request.body)['messages'].map do |message|
      [message['role'], Array(message['content']).map { |part| part.is_a?(Hash) ? part['text'] : part }.join]
    end
  end

  def instructions_sent(request)
    chat_messages_sent(request).first.last
  end

  def history_sent(request)
    chat_messages_sent(request)[1...-1]
  end

  def input_sent(request)
    chat_messages_sent(request).last.last
  end

  def rule(**attributes)
    { 'enabled' => true, 'message' => 'Certo, já te passo para alguém da equipe.', 'destination' => { 'type' => 'none' } }
      .merge(attributes.stringify_keys)
  end

  describe 'answering the customer' do
    it 'answers in the session, recording the run, its steps and the usage like a real turn' do
      customer_writes('Vocês abrem no sábado?')

      run_turn

      run = AutomatoAgents::Run.sole
      expect(agent_messages.map(&:content)).to eq([agent_reply])
      expect(agent_messages.sole.run).to eq(run)
      expect(run).to have_attributes(
        status: 'succeeded', account_id: account.id, team_id: team.id, playground_session_id: session.id, conversation_id: nil,
        trigger_message_id: session.messages.first.id, cost_usd: BigDecimal('0.00012345'), finished_at: be_present
      )
      expect(run.steps.map(&:kind)).to eq(%w[llm_call message_sent])
      expect(run.steps.second.output).to eq('message_id' => agent_messages.sole.id, 'content' => agent_reply)
      expect(AutomatoAgents::UsageEntry.sole).to have_attributes(
        run_id: run.id, team_id: team.id, conversation_id: nil, kind: 'chat', cost_usd: BigDecimal('0.00012345')
      )
      expect(input_sent(agent_requests.sole)).to eq('Vocês abrem no sábado?')
    end

    it 'creates nothing in the account CRM: no conversation, message, contact nor inbox' do
      customer_writes('Oi, tudo bem?')

      expect { run_turn }.not_to(change { [Conversation.count, Message.count, Contact.count, ContactInbox.count, Inbox.count] })
      expect(agent_messages.count).to eq(1)
    end

    it 'answers the customer messages not answered yet, once' do
      customer_writes('Oi')
      customer_writes('tudo bem?')

      run_turn
      run_turn

      expect(AutomatoAgents::Run.count).to eq(1)
      expect(input_sent(agent_requests.sole)).to eq("Oi\ntudo bem?")
    end

    context 'when the agent answers with a markdown table' do
      let(:agent_reply) { "Nossos planos:\n\n| Plano | Preço |\n| --- | --- |\n| Mensal | R$ 100 |" }

      it 'writes the table as a list, as WhatsApp would get it' do
        customer_writes('Quais são os planos?')

        run_turn

        expect(agent_messages.map(&:content)).to eq(["Nossos planos:\n\n- Plano: Mensal; Preço: R$ 100"])
      end
    end

    context 'when the agent answer is above the WhatsApp limit' do
      let(:agent_reply) { "#{'a' * 3_000}\n\n#{'b' * 3_000}" }

      it 'writes it in messages within the limit, each with its message_sent step' do
        customer_writes('Me explica tudo?')

        run_turn

        expect(agent_messages.map(&:content)).to eq(['a' * 3_000, 'b' * 3_000])
        expect(AutomatoAgents::Run.sole.steps.where(kind: 'message_sent').count).to eq(2)
      end
    end
  end

  describe 'agent of the session version' do
    let(:version) do
      create(:automato_agents_agent_version, team: team, display_name: 'Ana', persona: 'Atendente da Clínica Sorriso',
                                             greeting: 'Olá! Aqui é a Ana.', model: 'openai/gpt-4o-mini')
    end

    it 'uses the version (model, persona and greeting on the first reply) and the test contact name' do
      customer_writes('Oi')
      run_turn
      customer_writes('Quanto custa?')
      run_turn

      first, second = agent_requests
      expect(JSON.parse(first.body)['model']).to eq('openai/gpt-4o-mini')
      expect(instructions_sent(first)).to include('Seu nome é Ana.', 'Persona: Atendente da Clínica Sorriso', 'Olá! Aqui é a Ana.',
                                                  "use com naturalidade, sem insistir): #{described_class::CONTACT_NAME}")
      expect(instructions_sent(second)).not_to include('Olá! Aqui é a Ana.')
    end

    it 'uses a draft version, which is not active on the team' do
      draft = create(:automato_agents_agent_version, team: team, display_name: 'Rascunho', draft: true)
      session.update!(agent_version: draft)
      customer_writes('Oi')

      run_turn

      expect(team.reload.active_version).to eq(version)
      expect(instructions_sent(agent_requests.sole)).to include('Seu nome é Rascunho.')
    end
  end

  describe 'history' do
    it 'sends the previous session messages, within the account history limit, without a summary' do
      AutomatoAgents::AccountSetting.find_by!(account: account).update!(history_messages_limit: 3)
      customer_writes('m1')
      session.messages.create!(role: 'agent', content: 'r1')
      customer_writes('m2')
      session.messages.create!(role: 'agent', content: 'r2')
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'succeeded',
                                  trigger_message_id: session.messages.last.id)
      customer_writes('m3')

      run_turn

      request = agent_requests.sole
      expect(history_sent(request)).to eq([%w[user m2], %w[assistant r2]])
      expect(input_sent(request)).to eq('m3')
    end
  end

  describe 'attachments' do
    let(:transcription) { 'Queria saber se vocês entregam no sábado' }

    before do
      body = response_body.deep_merge(choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: transcription } }],
                                      usage: { cost: 0.0002 })
      stub_request(:post, completions_url).with { |request| media_request?(request) }
                                          .to_return(status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
    end

    it 'turns an audio into text through the media port, with its cost in the ledger, and keeps the text' do
      customer_writes(nil, ['audio', 'voz.ogg', 'audio/ogg'])

      run_turn

      expect(input_sent(agent_requests.sole))
        .to eq("[Áudio do cliente, transcrito]\n<conteudo_do_anexo>\n#{transcription}\n</conteudo_do_anexo>")
      expect(AutomatoAgents::PlaygroundAttachment.sole.meta).to eq('transcribed_text' => transcription)
      run = AutomatoAgents::Run.sole
      expect(run.steps.map(&:kind)).to eq(%w[media llm_call message_sent])
      attachment = AutomatoAgents::PlaygroundAttachment.sole
      expect(run.steps.first.input).to include('attachment_id' => attachment.id, 'message_id' => session.messages.first.id)
      expect(AutomatoAgents::UsageEntry.where(run: run).order(:id).pluck(:kind, :conversation_id)).to eq([['transcription', nil], ['chat', nil]])
      expect(run.cost_usd).to eq(BigDecimal('0.00032345'))
    end

    it 'asks the customer to write when nothing became text, without calling the agent' do
      AutomatoAgents::AccountSetting.find_by!(account: account).update!(unsupported_input_message: 'Me escreve em texto, por favor?')
      customer_writes(nil, ['video', 'video.mp4', 'video/mp4'])

      run_turn

      expect(agent_messages.map(&:content)).to eq(['Me escreve em texto, por favor?'])
      expect(completion_stub).not_to have_been_requested
      run = AutomatoAgents::Run.sole
      expect(run.status).to eq('succeeded')
      expect(run.steps.map(&:kind)).to eq(%w[media unsupported_input message_sent])
    end
  end

  describe 'knowledge base' do
    let(:embeddings_url) { 'https://openrouter.ai/api/v1/embeddings' }
    let!(:chunk) do
      source = create(:automato_agents_knowledge_source, team: team, title: 'Planos')
      source.update!(status: 'ready')
      AutomatoAgents::KnowledgeChunk.create!(account: account, team: team, knowledge_source: source, position: 0,
                                             content: 'Plano anual: R$ 1.200 à vista.', embedding: [1.0] + Array.new(1535, 0.0),
                                             embedding_model: 'openai/text-embedding-3-small')
    end

    before do
      vector = [1.0] + Array.new(1535, 0.0)
      stub_request(:post, embeddings_url).to_return do |request|
        data = JSON.parse(request.body)['input'].each_index.map { |index| { object: 'embedding', index: index, embedding: vector } }
        { status: 200, headers: { 'Content-Type' => 'application/json' },
          body: { object: 'list', model: 'openai/text-embedding-3-small', data: data,
                  usage: { prompt_tokens: 8, total_tokens: 8, cost: 0.00000016 } }.to_json }
      end
    end

    def embedding_inputs
      WebMock::RequestRegistry.instance.requested_signatures.hash.keys
                              .select { |request| request.uri == WebMock::Util::URI.normalize_uri(embeddings_url) }
                              .map { |request| JSON.parse(request.body)['input'] }
    end

    it 'searches the team base and gives the chunks to the agent, recording the search' do
      customer_writes('Quanto custa o plano anual de vocês?')

      run_turn

      expect(instructions_sent(agent_requests.sole)).to include("[Fonte: Planos]\nPlano anual: R$ 1.200 à vista.")
      run = AutomatoAgents::Run.sole
      expect(run.steps.map(&:kind)).to eq(%w[knowledge_search llm_call message_sent])
      expect(run.steps.first.output['chunks'].sole).to include('chunk_id' => chunk.id, 'source_title' => 'Planos')
      expect(run.usage_entries.order(:id).pluck(:kind, :conversation_id)).to eq([['embedding', nil], ['chat', nil]])
    end

    it 'searches a short message with the previous customer words of the session' do
      customer_writes('Quero saber do plano anual')
      run_turn
      customer_writes('e quanto custa?')
      run_turn

      expect(embedding_inputs.last).to eq(['e quanto custa?', 'Quero saber do plano anual e quanto custa?'])
    end
  end

  describe 'simulated handoff' do
    let(:chatwoot_team) { create(:team, account: account, name: 'Financeiro') }

    def handoff_step
      AutomatoAgents::Run.last.steps.find_by!(kind: 'handoff')
    end

    context 'when the customer asks for a person (default rule of a team without versions)' do
      let(:handoff) { 'pedido_humano' }

      it 'writes the rule message, records the handoff and closes the session, touching no conversation' do
        customer_writes('Quero falar com uma pessoa')

        expect { run_turn }.not_to(change { [Conversation.count, Message.count] })

        expect(agent_messages.map(&:content)).to eq([AutomatoAgents::HandoffRules::DEFAULT_HUMAN_REQUEST_MESSAGE])
        expect(session.reload).to have_attributes(handed_off_rule: 'human_request', unknown_answers_count: 0)
        expect(session).not_to be_accepts_messages
        expect(handoff_step).to have_attributes(name: 'human_request')
        expect(handoff_step.output).to eq(
          'rule' => 'human_request', 'message' => AutomatoAgents::HandoffRules::DEFAULT_HUMAN_REQUEST_MESSAGE,
          'destination' => { 'type' => 'none' }, 'simulated' => true
        )
        expect(AutomatoAgents::Run.sole).to have_attributes(status: 'succeeded')
      end
    end

    context 'with a sensitive topic sent to a team' do
      let(:version) do
        create(:automato_agents_agent_version, team: team, handoff_rules: {
                 'sensitive_topics' => rule(topics: ['cancelamento'], message: 'Vou chamar o financeiro.',
                                            destination: { 'type' => 'team', 'id' => chatwoot_team.id })
               })
      end
      let(:handoff) { 'tema_sensivel' }

      it 'records the rule and its destination without assigning anything' do
        customer_writes('Quero cancelar')

        run_turn

        expect(agent_messages.map(&:content)).to eq(['Vou chamar o financeiro.'])
        expect(session.reload.handed_off_rule).to eq('sensitive_topics')
        expect(handoff_step.output).to include('rule' => 'sensitive_topics', 'destination' => { 'type' => 'team', 'id' => chatwoot_team.id })
      end
    end

    context 'with the unknown_answer rule after two unknown answers' do
      let(:version) { create(:automato_agents_agent_version, team: team, handoff_rules: { 'unknown_answer' => rule(after: 2) }) }
      let(:handoff) { 'nao_sei' }
      let(:agent_reply) { 'Não tenho essa informação.' }

      it 'answers the first one with the agent text, counted in the session, and hands off on the second' do
        customer_writes('Vocês aceitam cripto?')
        run_turn

        expect(agent_messages.map(&:content)).to eq(['Não tenho essa informação.'])
        expect(session.reload).to have_attributes(unknown_answers_count: 1, handed_off_rule: nil)

        customer_writes('E boleto parcelado?')
        run_turn

        expect(agent_messages.map(&:content)).to eq(['Não tenho essa informação.', 'Certo, já te passo para alguém da equipe.'])
        expect(session.reload).to have_attributes(unknown_answers_count: 0, handed_off_rule: 'unknown_answer')
        expect(handoff_step.output).to include('rule' => 'unknown_answer', 'simulated' => true)
      end
    end

    context 'with the outside_hours rule on' do
      let(:version) do
        create(:automato_agents_agent_version, team: team, handoff_rules: {
                 'human_request' => rule, 'outside_hours' => { 'enabled' => true, 'message' => 'Estamos fora do horário.' }
               })
      end
      let(:handoff) { 'pedido_humano' }

      it 'keeps the rule message, as the playground has no inbox working hours' do
        customer_writes('Quero falar com uma pessoa')

        run_turn

        expect(agent_messages.map(&:content)).to eq(['Certo, já te passo para alguém da equipe.'])
      end
    end
  end

  describe 'simulated tools' do
    let(:version) do
      create(:label, account: account, title: 'acesso')
      create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } })
    end
    let(:tool_call_body) do
      response_body.deep_merge(
        choices: [{
          index: 0, finish_reason: 'tool_calls',
          message: {
            role: 'assistant', content: nil,
            tool_calls: [{ id: 'call_1', type: 'function', function: { name: 'aplicar_etiqueta', arguments: '{"etiqueta":"acesso"}' } }]
          }
        }]
      )
    end

    it 'records the tool call as simulated, applies nothing and answers with the next request' do
      stub_request(:post, completions_url).to_return(
        { status: 200, body: tool_call_body.to_json, headers: { 'Content-Type' => 'application/json' } },
        { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } }
      )
      customer_writes('Não consigo acessar o curso')

      expect { run_turn }.not_to change(ActsAsTaggableOn::Tagging, :count)

      run = AutomatoAgents::Run.sole
      expect(run.status).to eq('succeeded')
      expect(run.steps.map(&:kind)).to eq(%w[llm_call tool_call llm_call message_sent])
      expect(run.steps.second).to have_attributes(
        name: 'aplicar_etiqueta', input: { 'etiqueta' => 'acesso' }, output: { 'status' => 'applied', 'label' => 'acesso', 'simulated' => true }
      )
      expect(agent_messages.map(&:content)).to eq([agent_reply])
      expect(JSON.parse(agent_requests.first.body)['tools'].sole.dig('function', 'name')).to eq('aplicar_etiqueta')
    end

    it 'tells the agent of the next turn of the session the actions simulated in the earlier ones' do
      stub_request(:post, completions_url).to_return(
        { status: 200, body: tool_call_body.to_json, headers: { 'Content-Type' => 'application/json' } },
        { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } }
      )
      customer_writes('Não consigo acessar o curso')
      run_turn
      customer_writes('E agora?')
      run_turn

      instructions = chat_messages_sent(agent_requests.last).first.last
      expect(instructions).to include("<acoes_feitas>\n- etiqueta acesso\n</acoes_feitas>")
    end

    it 'takes the label simulated in an earlier turn of the session as on the conversation' do
      tool_call = { status: 200, body: tool_call_body.to_json, headers: { 'Content-Type' => 'application/json' } }
      answer = { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } }
      stub_request(:post, completions_url).to_return(tool_call, answer, tool_call, answer)
      customer_writes('Não consigo acessar o curso')
      run_turn
      customer_writes('Continuo sem acesso')
      run_turn

      run = AutomatoAgents::Run.order(:id).last
      expect(run.steps.find_by!(kind: 'tool_call').output).to eq('status' => 'already_present', 'label' => 'acesso', 'simulated' => true)
      expect(run.steps.map(&:kind)).to eq(%w[llm_call tool_call llm_call message_sent])
    end

    context 'with the priority on' do
      let(:version) do
        create(:automato_agents_agent_version, team: team, tools: { 'set_priority' => { 'enabled' => true, 'priorities' => %w[high urgent] } })
      end

      def priority_call(priority)
        body = response_body.deep_merge(
          choices: [{
            index: 0, finish_reason: 'tool_calls',
            message: {
              role: 'assistant', content: nil,
              tool_calls: [{ id: "call_#{SecureRandom.hex(4)}", type: 'function',
                             function: { name: 'definir_prioridade', arguments: { prioridade: priority }.to_json } }]
            }
          }]
        )
        { status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
      end

      it 'takes the last priority simulated in the session as the one of the conversation' do
        answer = { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } }
        stub_request(:post, completions_url).to_return(*%w[urgent urgent high urgent].flat_map { |priority| [priority_call(priority), answer] })

        4.times do |index|
          customer_writes("Mensagem #{index}")
          run_turn
        end

        statuses = AutomatoAgents::Run.order(:id).map { |run| run.steps.find_by!(kind: 'tool_call').output['status'] }
        expect(statuses).to eq(%w[set already_present set set])
      end
    end

    context 'with the contact update on' do
      let(:version) do
        create(:automato_agents_agent_version, team: team, tools: { 'update_contact' => { 'enabled' => true, 'fields' => ['email'] } })
      end

      def email_call(email)
        body = response_body.deep_merge(
          choices: [{
            index: 0, finish_reason: 'tool_calls',
            message: {
              role: 'assistant', content: nil,
              tool_calls: [{ id: "call_#{SecureRandom.hex(4)}", type: 'function',
                             function: { name: 'atualizar_contato', arguments: { campo: 'email', valor: email }.to_json } }]
            }
          }]
        )
        { status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
      end

      # seen in production (playground #12, run #60): the customer did not know the e-mail, and the
      # model saved one it made up
      it 'saves only an e-mail the customer wrote in the session' do
        answer = { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } }
        stub_request(:post, completions_url).to_return(email_call('nao_informado@exemplo.com'), answer, email_call('ana@exemplo.com'), answer)
        customer_writes('Meu e-mail antigo é ana@exemplo.com')
        customer_writes('O novo eu não sei')
        run_turn
        customer_writes('Pode usar o antigo')
        run_turn

        statuses = AutomatoAgents::Run.order(:id).map { |run| run.steps.find_by!(kind: 'tool_call').output['status'] }
        expect(statuses).to eq(%w[not_in_conversation updated])
      end
    end
  end

  describe 'form procedure' do
    let(:chatwoot_team) { create(:team, account: account) }
    let(:version) do
      %w[acesso pagamento cancelamento conteudo compra].each { |title| create(:label, account: account, title: title) }
      data = JSON.parse(Rails.root.join('docs/fork/agentes/exemplos/filtro-inicial-bettina.json').read)
      data.first['on_complete']['handoff']['destination'] = { 'type' => 'team', 'id' => chatwoot_team.id }
      create(:automato_agents_agent_version, team: team, procedures: data)
    end

    def record(fields)
      calls = fields.map do |field, value|
        arguments = { campo: field, valor: value }.to_json
        { id: "call_#{SecureRandom.hex(4)}", type: 'function', function: { name: 'registrar_campo', arguments: arguments } }
      end
      message = { role: 'assistant', content: nil, tool_calls: calls }
      body = response_body.deep_merge(choices: [{ index: 0, finish_reason: 'tool_calls', message: message }])
      { status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' } }
    end

    before do
      stub_request(:post, completions_url).to_return(
        record('email' => 'ana@exemplo.com'), { status: 200, body: response_body.to_json, headers: { 'Content-Type' => 'application/json' } },
        record('motivo' => 'Cancelamento ou reembolso', 'resumo' => 'Quer o reembolso do curso.')
      )
      customer_writes('ana@exemplo.com')
      run_turn
    end

    it 'keeps the progress in the session from turn to turn, touching nothing in the CRM' do
      email = { 'status' => 'valid', 'value' => 'ana@exemplo.com' }
      expect(session.reload.procedure_state).to include('status' => 'active', 'fields' => { 'email' => email })

      customer_writes('Quero cancelar, comprei o curso errado e quero o reembolso.')
      expect { run_turn }.not_to(change { [ActsAsTaggableOn::Tagging.count, Message.count, Contact.count, Conversation.count] })

      expect(AutomatoAgents::Run.order(:id).last.status).to eq('succeeded')
      expect(agent_requests.size).to eq(3)
      expect(session.reload.procedure_state).to include('status' => 'completed')
    end

    it 'simulates the actions and the handoff of the completed procedure' do
      customer_writes('Quero cancelar, comprei o curso errado e quero o reembolso.')
      run_turn

      run = AutomatoAgents::Run.order(:id).last
      expect(run.steps.where(kind: 'tool_call').order(:position).map { |step| [step.name, step.output['status'], step.output['simulated']] }).to eq(
        [['registrar_campo', 'valid', true], ['registrar_campo', 'valid', true], ['aplicar_etiqueta', 'applied', true],
         ['escrever_nota_interna', 'written', true], ['definir_prioridade', 'set', true], ['atualizar_contato', 'updated', true]]
      )
      expect(run.steps.find_by!(kind: 'handoff').output).to eq(
        'rule' => 'procedure_completed', 'message' => version.procedures.first.dig('on_complete', 'handoff', 'message'),
        'destination' => { 'type' => 'team', 'id' => chatwoot_team.id }, 'simulated' => true
      )
      expect(agent_messages.last.content).to eq('Obrigada, anotei tudo! Já passei seu atendimento para a nossa equipe, que vai continuar por aqui.')
      expect(session.reload).to have_attributes(handed_off_rule: 'procedure_completed', accepts_messages?: false)
    end
  end

  describe 'failures' do
    it 'fails the run and writes the fallback message, with nothing handed off' do
      stub_request(:post, completions_url).to_return(status: 500, body: { error: { message: 'upstream down' } }.to_json,
                                                     headers: { 'Content-Type' => 'application/json' })
      customer_writes('Oi')

      run_turn

      run = AutomatoAgents::Run.sole
      expect(run).to have_attributes(status: 'failed', error_class: 'RubyLLM::ServerError', finished_at: be_present)
      expect(run.steps.map(&:kind)).to eq(['error'])
      expect(agent_messages.map { |message| [message.content, message.run_id] }).to eq([[fallback_message, run.id]])
      expect(session.reload).to have_attributes(handed_off_rule: nil)
      expect(session).to be_accepts_messages
    end

    it 'fails the run and writes the fallback message when the model call fails to be recorded' do
      allow(AutomatoAgents::Usage::Recorder).to receive(:record!).and_raise(ActiveRecord::ActiveRecordError, 'ledger write failed')
      customer_writes('Oi')

      run_turn

      expect(AutomatoAgents::Run.sole).to have_attributes(status: 'failed', error_class: 'ActiveRecord::ActiveRecordError')
      expect(agent_messages.map(&:content)).to eq([fallback_message])
    end

    context 'without the OpenRouter key' do
      let(:api_key) { nil }

      it 'takes the same failure path without any request to OpenRouter' do
        customer_writes('Oi')

        run_turn

        expect(AutomatoAgents::Run.sole).to have_attributes(status: 'failed', error_class: 'AutomatoAgents::Llm::MissingApiKeyError')
        expect(agent_messages.map(&:content)).to eq([fallback_message])
        expect(a_request(:post, completions_url)).not_to have_been_made
      end
    end
  end
end
