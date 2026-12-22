require 'rails_helper'

RSpec.describe 'Super Admin automato agents playground', type: :request do
  let(:super_admin) { create(:super_admin, name: 'Mateus Admin') }
  let(:account) { create(:account, name: 'Clínica Sorriso') }
  let(:team) { create(:automato_agents_team, account: account, name: 'Atendimento') }
  let!(:active_version) { create(:automato_agents_agent_version, team: team, display_name: 'Ana') }
  let(:session) { create(:automato_agents_playground_session, team: team, agent_version: active_version) }

  def open_session(**attributes)
    post '/super_admin/automato_agents/playground_sessions', params: { automato_agents_playground_session: attributes }
  end

  def send_message(target = session, **params)
    post "/super_admin/automato_agents/playground_sessions/#{target.id}/messages", params: params
  end

  def answered_turn(customer_message, *replies, **attributes)
    run = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'succeeded',
                                      trigger_message_id: customer_message.id, started_at: 2.seconds.ago, finished_at: Time.current, **attributes)
    replies.each { |reply| session.messages.create!(role: 'agent', content: reply, run: run) }
    run
  end

  def refresh_meta
    '<meta http-equiv="refresh"'
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects every action without opening sessions nor sending messages' do
      get '/super_admin/automato_agents/playground_sessions'
      expect(response).to have_http_status(:redirect)

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"
      expect(response).to have_http_status(:redirect)

      open_session(team_id: team.id)
      expect(response).to have_http_status(:redirect)

      sign_in(create(:user, account: account, role: :administrator), scope: :user)
      send_message(content: 'Oi')
      expect(response).to have_http_status(:redirect)
      expect(AutomatoAgents::PlaygroundSession.count).to eq(1)
      expect(AutomatoAgents::PlaygroundMessage.count).to eq(0)
      expect(AutomatoAgents::Playground::TurnJob).not_to have_been_enqueued
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(super_admin, scope: :super_admin)
    end

    it 'opens a session with the active version, recording the author' do
      open_session(team_id: team.id, agent_version_id: active_version.id)

      opened = AutomatoAgents::PlaygroundSession.sole
      expect(response).to redirect_to("/super_admin/automato_agents/playground_sessions/#{opened.id}")
      expect(opened).to have_attributes(team_id: team.id, account_id: account.id, agent_version_id: active_version.id, author_id: super_admin.id)
    end

    it 'opens a session with a draft, keeping the active version of the team' do
      draft = create(:automato_agents_agent_version, team: team, display_name: 'Rascunho', draft: true)

      open_session(team_id: team.id, agent_version_id: draft.id)

      expect(AutomatoAgents::PlaygroundSession.sole.agent_version).to eq(draft)
      expect(team.reload.active_version).to eq(active_version)
      follow_redirect!
      expect(response.body).to include('Version 2: Rascunho', 'draft')
    end

    it 'refuses a version of another team with 422' do
      other_version = create(:automato_agents_agent_version, display_name: 'Outra')

      open_session(team_id: team.id, agent_version_id: other_version.id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('must be a version of the team')
      expect(AutomatoAgents::PlaygroundSession.count).to eq(0)
    end

    it 'asks for the team, then offers its versions with the active one picked' do
      draft = create(:automato_agents_agent_version, team: team, display_name: 'Rascunho', draft: true)

      get '/super_admin/automato_agents/playground_sessions/new'
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Clínica Sorriso · Atendimento')

      get "/super_admin/automato_agents/playground_sessions/new?team_id=#{team.id}"
      expect(response).to have_http_status(:success)
      body = CGI.unescapeHTML(response.body)
      expect(body).to include(%(<option selected="selected" value="#{active_version.id}">Version 1: Ana (active)</option>),
                              %(<option value="#{draft.id}">Version 2: Rascunho (draft)</option>))
    end

    it 'sends a customer message with attachments and enqueues its turn' do
      audio = Rack::Test::UploadedFile.new(StringIO.new('OggS'), 'audio/ogg', original_filename: 'voz.ogg')
      document = Rack::Test::UploadedFile.new(StringIO.new('%PDF'), 'application/pdf', original_filename: 'tabela.pdf')

      send_message(content: 'Segue o áudio', files: ['', audio, document])

      expect(response).to redirect_to("/super_admin/automato_agents/playground_sessions/#{session.id}")
      message = session.messages.sole
      expect(message).to have_attributes(role: 'customer', content: 'Segue o áudio')
      expect(message.attachments.map { |attachment| [attachment.file_type, attachment.file.filename.to_s] })
        .to eq([%w[audio voz.ogg], %w[file tabela.pdf]])
      expect(AutomatoAgents::Playground::TurnJob).to have_been_enqueued.with(session.id)
    end

    it 'refuses with 422 a message without text nor attachments' do
      send_message(content: ' ')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('Write a message or attach a file')
      expect(session.messages).to be_empty
      expect(AutomatoAgents::Playground::TurnJob).not_to have_been_enqueued
    end

    describe 'attachment limits' do
      def upload(name, bytes: 'bytes')
        Rack::Test::UploadedFile.new(StringIO.new(bytes), 'text/plain', original_filename: name)
      end

      # Blobs are counted around the request: other specs may leave blobs behind.
      def expect_refused(warning, &)
        expect(&).not_to change(ActiveStorage::Blob, :count)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.body).to include(warning)
        expect(AutomatoAgents::PlaygroundMessage.count).to eq(0)
        expect(AutomatoAgents::Playground::TurnJob).not_to have_been_enqueued
      end

      it 'refuses with 422 a value that is not a file' do
        expect_refused('Send the attachments as files.') { send_message(content: 'Oi', files: ['abc']) }
      end

      it 'refuses with 422 more than 5 files' do
        files = Array.new(6) { |index| upload("arquivo#{index}.txt") }

        expect_refused('Attach at most 5 files per message') { send_message(content: 'Oi', files: files) }
      end

      it 'refuses with 422 a file over the largest media file of the account' do
        create(:automato_agents_account_setting, account: account, media_max_file_mb: 1)

        files = [upload('grande.txt', bytes: 'a' * (1.megabyte + 1))]

        expect_refused('Attachment must be at most 1 MB (the largest media file of the account)') { send_message(content: 'Oi', files: files) }
      end

      it 'takes 5 files within the limit' do
        send_message(files: Array.new(5) { |index| upload("arquivo#{index}.txt") })

        expect(response).to redirect_to("/super_admin/automato_agents/playground_sessions/#{session.id}")
        expect(session.messages.sole.attachments.size).to eq(5)
      end
    end

    it 'refuses with 422 a message while the turn is pending' do
      session.messages.create!(role: 'customer', content: 'Oi')

      send_message(content: 'Tem alguém aí?')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('Wait for the agent to answer before sending another message.')
      expect(session.messages.count).to eq(1)
      expect(AutomatoAgents::Playground::TurnJob).not_to have_been_enqueued
    end

    it 'refuses with 422 a message after the handoff' do
      session.update!(handed_off_rule: 'human_request')

      send_message(content: 'Oi?')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('This conversation was handed off and takes no more messages.')
      expect(session.messages).to be_empty
    end

    it 'shows the conversation with the chunks, model, duration and cost of each turn, and the session cost' do
      question = session.messages.create!(role: 'customer', content: 'Quanto custa o plano anual?')
      question.attachments.create!(file_type: 'audio', meta: { 'transcribed_text' => 'quanto custa o anual' },
                                   file: { io: StringIO.new('OggS'), filename: 'voz.ogg', content_type: 'audio/ogg' })
      run = answered_turn(question, 'O plano anual custa R$ 1.200.', cost_usd: BigDecimal('0.00012345'))
      run.add_step!(kind: 'knowledge_search', name: 'hybrid',
                    output: { chunks: [
                      { rank: 1, source_title: 'Tabela de preços', position: 2, score: 0.0327868, similarity: 0.7134 },
                      { rank: 2, source_title: 'FAQ', position: 0, score: 0.0161, similarity: nil }
                    ] })
      run.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite')

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"

      expect(response).to have_http_status(:success)
      body = CGI.unescapeHTML(response.body)
      expect(body).to include("Playground ##{session.id}", 'Atendimento', 'Version 1: Ana', 'Quanto custa o plano anual?',
                              'voz.ogg', 'quanto custa o anual', 'O plano anual custa R$ 1.200.',
                              'Tabela de preços, chunk 2 (similarity 0.71)', 'FAQ, chunk 0 (found by words only)',
                              'google/gemini-3.1-flash-lite', '2000 ms',
                              'US$ 0.000123', "/super_admin/automato_agents/runs/#{run.id}", 'Session cost')
      expect(body).not_to include(refresh_meta)
      expect(body).to include(%(action="/super_admin/automato_agents/playground_sessions/#{session.id}/messages"))
    end

    it 'shows the simulated tool calls of each turn' do
      question = session.messages.create!(role: 'customer', content: 'Não consigo acessar')
      run = answered_turn(question, 'Vou te ajudar com o acesso.')
      run.add_step!(kind: 'tool_call', name: 'aplicar_etiqueta', input: { etiqueta: 'acesso' },
                    output: { status: 'applied', label: 'acesso', simulated: true })

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"

      expect(CGI.unescapeHTML(response.body)).to include('Actions:', 'Apply label "acesso": applied (simulated, nothing applied)')
    end

    it 'escapes what the customer and the model wrote' do
      question = session.messages.create!(role: 'customer', content: '<script>alert("cliente")</script>')
      answered_turn(question, '<script>alert("modelo")</script>')

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"

      expect(response.body).not_to include('<script>alert(')
      expect(response.body).to include('&lt;script&gt;alert(&quot;cliente&quot;)&lt;/script&gt;',
                                       '&lt;script&gt;alert(&quot;modelo&quot;)&lt;/script&gt;')
    end

    it 'reloads itself only while a customer message waits for its turn, without the form' do
      question = session.messages.create!(role: 'customer', content: 'Oi')

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"
      expect(response.body).to include(refresh_meta, 'The agent is answering')
      expect(response.body).not_to include("/playground_sessions/#{session.id}/messages")

      answered_turn(question, 'Olá!')

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"
      expect(response.body).not_to include(refresh_meta)
      expect(response.body).to include("/playground_sessions/#{session.id}/messages")
    end

    it 'shows where the conversation would go after a handoff, without the form' do
      # the core keeps team names downcased
      chatwoot_team = create(:team, account: account, name: 'Financeiro')
      question = session.messages.create!(role: 'customer', content: 'Quero cancelar')
      run = answered_turn(question, 'Vou chamar o financeiro.')
      run.add_step!(kind: 'handoff', name: 'sensitive_topics',
                    output: { rule: 'sensitive_topics', destination: { type: 'team', id: chatwoot_team.id }, simulated: true })
      session.update!(handed_off_rule: 'sensitive_topics')

      get "/super_admin/automato_agents/playground_sessions/#{session.id}"

      expect(response.body).to include('The conversation would go to: financeiro by the rule Sensitive topics.', 'New conversation')
      expect(response.body).not_to include("/playground_sessions/#{session.id}/messages", refresh_meta)
    end

    it 'lists the sessions' do
      session

      get '/super_admin/automato_agents/playground_sessions'

      expect(response).to have_http_status(:success)
      expect(response.body).to include("/super_admin/automato_agents/playground_sessions/#{session.id}", 'Atendimento', 'Version 1: Ana')
    end

    it 'has no edit, update nor destroy' do
      get "/super_admin/automato_agents/playground_sessions/#{session.id}/edit"
      expect(response).to have_http_status(:not_found)

      delete "/super_admin/automato_agents/playground_sessions/#{session.id}"
      expect(response).to have_http_status(:not_found)
      expect(AutomatoAgents::PlaygroundSession.count).to eq(1)
    end
  end
end
