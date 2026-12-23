require 'rails_helper'

RSpec.describe 'Super Admin automato agents agent versions', type: :request do
  let(:super_admin) { create(:super_admin, name: 'Mateus Admin') }
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account, name: 'Vendas') }

  def create_version(**attributes)
    post '/super_admin/automato_agents/agent_versions', params: { automato_agents_agent_version: attributes }
  end

  def save_version(**attributes)
    create(:automato_agents_agent_version, team: team, **attributes)
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects without creating nor restoring versions' do
      version = save_version

      get '/super_admin/automato_agents/agent_versions'
      expect(response).to have_http_status(:redirect)

      create_version(team_id: team.id, display_name: 'Clara')
      expect(response).to have_http_status(:redirect)

      post "/super_admin/automato_agents/agent_versions/#{version.id}/restore"
      expect(response).to have_http_status(:redirect)
      expect(AutomatoAgents::AgentVersion.count).to eq(1)
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(super_admin, scope: :super_admin)
    end

    it 'creates a version numbered for the team, activates it and records the author' do
      save_version(display_name: 'Ana')

      create_version(team_id: team.id, display_name: 'Clara', persona: 'Recepcionista', tone: 'Acolhedor', instructions: 'Agende consultas',
                     greeting: 'Oi! Aqui é a Clara.', max_response_chars: '300', model: '', note: 'Tom mais leve')

      version = AutomatoAgents::AgentVersion.order(:id).last
      expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{version.id}")
      expect(version).to have_attributes(
        team_id: team.id, account_id: account.id, number: 2, display_name: 'Clara', persona: 'Recepcionista', tone: 'Acolhedor',
        instructions: 'Agende consultas', greeting: 'Oi! Aqui é a Clara.', max_response_chars: 300, note: 'Tom mais leve',
        author_id: super_admin.id
      )
      expect(version.model).to be_blank
      expect(team.reload.active_version).to eq(version)
    end

    it 'shows invalid values on the form with 422, without creating a version' do
      create_version(team_id: team.id, display_name: '', max_response_chars: '10')

      expect(response).to have_http_status(:unprocessable_entity)
      body = CGI.unescapeHTML(response.body)
      expect(body).to include("Display name can't be blank", 'Response limit (characters) must be greater than or equal to 50')
      expect(AutomatoAgents::AgentVersion.count).to eq(0)
      expect(team.reload.active_version).to be_nil
    end

    it 'shows a non numeric response limit as a form error' do
      create_version(team_id: team.id, display_name: 'Clara', max_response_chars: 'abc')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include('Response limit (characters) is not a number')
    end

    it 'prefills the new form with the active version of the team' do
      save_version(display_name: 'Clara', persona: 'Recepcionista da clínica', max_response_chars: 280, model: 'openai/gpt-5-mini')

      get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"

      expect(response).to have_http_status(:success)
      expect(response.body).to include('value="Clara"', 'Recepcionista da clínica', 'value="280"', 'value="openai/gpt-5-mini"')
      expect(response.body).to match(/<option selected="selected" value="#{team.id}">Vendas/)
    end

    it 'opens an empty new form for a team without versions or without a team' do
      get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"
      expect(response).to have_http_status(:success)

      get '/super_admin/automato_agents/agent_versions/new'
      expect(response).to have_http_status(:success)
    end

    it 'restores a version as a new active version with a note, keeping the history linear' do
      old = save_version(display_name: 'Ana', instructions: 'Instruções antigas')
      save_version(display_name: 'Bia')

      post "/super_admin/automato_agents/agent_versions/#{old.id}/restore"

      restored = AutomatoAgents::AgentVersion.order(:id).last
      expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{restored.id}")
      expect(flash[:notice]).to eq('Version 1 restored as version 3.')
      expect(restored).to have_attributes(number: 3, display_name: 'Ana', instructions: 'Instruções antigas', note: 'Restored from version 1',
                                          author_id: super_admin.id)
      expect(team.reload.active_version).to eq(restored)
      expect(AutomatoAgents::AgentVersion.where(team: team).count).to eq(3)
    end

    it 'saves a draft without activating it, offering to try it in the playground and to activate it' do
      active = save_version(display_name: 'Ana')

      get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"
      expect(response.body).to include('Save as draft (not activated; to try in the playground)')

      create_version(team_id: team.id, display_name: 'Clara', draft: '1')

      draft = AutomatoAgents::AgentVersion.order(:id).last
      expect(draft).to have_attributes(number: 2, draft: true)
      expect(team.reload.active_version).to eq(active)
      follow_redirect!
      expect(response.body).to include('Try in the playground', 'Activate this draft',
                                       "/super_admin/automato_agents/agent_versions/#{draft.id}/restore")
      expect(response.body).not_to include('Restore this version')
      body = CGI.unescapeHTML(response.body)
      expect(body).to include('automato_agents_playground_session[team_id]', 'automato_agents_playground_session[agent_version_id]')
      expect(body).to include(%(value="#{draft.id}"))
    end

    it 'lists the versions of a team, showing the active one, and shows a version with its restore action' do
      old = save_version(display_name: 'Ana')
      active = save_version(display_name: 'Bia')
      other_team_version = create(:automato_agents_agent_version, team: create(:automato_agents_team, account: account), display_name: 'Outra')

      get "/super_admin/automato_agents/agent_versions?team_id=#{team.id}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Ana', 'Bia')
      expect(response.body).not_to include('Outra')

      get "/super_admin/automato_agents/agent_versions/#{old.id}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Restore this version', "/super_admin/automato_agents/agent_versions/#{old.id}/restore")

      get "/super_admin/automato_agents/agent_versions/#{active.id}"
      expect(response.body).not_to include('Restore this version')
      expect(other_team_version).to be_persisted
    end

    it 'searches the versions by display name and team name' do
      save_version(display_name: 'Clarice')
      create(:automato_agents_agent_version, team: create(:automato_agents_team, account: account, name: 'Suporte'), display_name: 'Bianca')

      get '/super_admin/automato_agents/agent_versions', params: { search: 'clarice' }
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Clarice')
      expect(response.body).not_to include('Bianca')

      get '/super_admin/automato_agents/agent_versions', params: { search: 'suporte' }
      expect(response.body).to include('Bianca')
      expect(response.body).not_to include('Clarice')
    end

    it 'has no edit, update nor destroy' do
      version = save_version(display_name: 'Ana')

      get "/super_admin/automato_agents/agent_versions/#{version.id}/edit"
      expect(response).to have_http_status(:not_found)

      patch "/super_admin/automato_agents/agent_versions/#{version.id}", params: { automato_agents_agent_version: { display_name: 'X' } }
      expect(response).to have_http_status(:not_found)

      delete "/super_admin/automato_agents/agent_versions/#{version.id}"
      expect(response).to have_http_status(:not_found)
      expect(version.reload.display_name).to eq('Ana')
    end

    it 'links the team page to configuring the agent and to its versions' do
      save_version(display_name: 'Clara')

      get "/super_admin/automato_agents/teams/#{team.id}"

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Version 1: Clara', 'Configure agent', 'Versions',
                                       "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}",
                                       "/super_admin/automato_agents/agent_versions?team_id=#{team.id}")
    end

    it 'offers the playground with the active version on the team page' do
      version = save_version(display_name: 'Clara')

      get "/super_admin/automato_agents/teams/#{team.id}"

      body = CGI.unescapeHTML(response.body)
      expect(body).to include('Playground', 'action="/super_admin/automato_agents/playground_sessions"')
      expect(body).to include(%(name="automato_agents_playground_session[team_id]" value="#{team.id}"),
                              %(name="automato_agents_playground_session[agent_version_id]" value="#{version.id}"))
    end

    it 'shows the default agent on the page of a team without versions' do
      get "/super_admin/automato_agents/teams/#{team.id}"

      expect(response.body).to include('Default agent (no saved version)')
    end

    describe 'actions (tools)' do
      before do
        create(:label, account: account, title: 'acesso')
        create(:label, account: account, title: 'pagamento')
        create(:label, account: create(:account), title: 'de-outra-conta')
      end

      it 'creates a version with apply label on and the checked labels of the account' do
        create_version(team_id: team.id, display_name: 'Clara', tools: { add_label: { enabled: '1', labels: ['', 'acesso', 'pagamento'] } })

        version = AutomatoAgents::AgentVersion.sole
        expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{version.id}")
        expect(version.tools).to eq('add_label' => { 'enabled' => true, 'labels' => %w[acesso pagamento] })
      end

      it 'creates a version with apply label off and no label checked' do
        create_version(team_id: team.id, display_name: 'Clara', tools: { add_label: { enabled: '0', labels: [''] } })

        expect(AutomatoAgents::AgentVersion.sole.tools).to eq('add_label' => { 'enabled' => false, 'labels' => [] })
      end

      it 'shows a label that is not of the account, or apply label on without labels, on the form with 422' do
        create_version(team_id: team.id, display_name: 'Clara', tools: { add_label: { enabled: '1', labels: ['', 'acesso', 'de-outra-conta'] } })

        expect(response).to have_http_status(:unprocessable_entity)
        expect(CGI.unescapeHTML(response.body)).to include('Actions have labels that are not of the account of the version: de-outra-conta')

        create_version(team_id: team.id, display_name: 'Clara', tools: { add_label: { enabled: '1', labels: [''] } })

        expect(response).to have_http_status(:unprocessable_entity)
        expect(CGI.unescapeHTML(response.body)).to include('Actions need at least one label in "Apply label" while it is on')
        expect(AutomatoAgents::AgentVersion.count).to eq(0)
      end

      it 'shows an action posted out of shape on the form with 422' do
        create_version(team_id: team.id, display_name: 'Clara', tools: { add_label: [{ enabled: '1' }] })

        expect(response).to have_http_status(:unprocessable_entity)
        expect(AutomatoAgents::AgentVersion.count).to eq(0)
      end

      it 'shows the actions of a version' do
        on = save_version(tools: { 'add_label' => { 'enabled' => true, 'labels' => %w[acesso pagamento] } })
        off = save_version

        get "/super_admin/automato_agents/agent_versions/#{on.id}"
        expect(CGI.unescapeHTML(response.body)).to include('Actions', 'Apply label:', 'Labels: acesso, pagamento')

        get "/super_admin/automato_agents/agent_versions/#{off.id}"
        expect(CGI.unescapeHTML(response.body)).to match(%r{Apply label:</span>\s*<span class="text-n-slate-11">Off})
      end

      it 'prefills the actions of the active version, offering only the labels of the team account' do
        save_version(tools: { 'add_label' => { 'enabled' => true, 'labels' => ['pagamento'] } })

        get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"

        body = CGI.unescapeHTML(response.body)
        expect(body).to match(/id="automato_agents_agent_version_tools_add_label_enabled" value="1" class="[^"]*" checked="checked"/)
        labels_name = Regexp.escape('name="automato_agents_agent_version[tools][add_label][labels][]"')
        expect(body).to match(%r{#{labels_name} id="[^"]*" value="acesso" class="[^"]*" />})
        expect(body).to match(/#{labels_name} id="[^"]*" value="pagamento" class="[^"]*" checked/)
        expect(body).not_to include('de-outra-conta')
      end

      it 'asks to open the form from the team page to choose labels and attributes' do
        get '/super_admin/automato_agents/agent_versions/new'

        expect(response.body).to include('Open this form from the team page (Configure agent) to pick the labels and attributes of its account.')
      end

      describe 'the actions of 2.2' do
        before do
          create(:custom_attribute_definition, account: account, attribute_key: 'motivo', attribute_display_name: 'Motivo',
                                               attribute_display_type: :list, attribute_model: :conversation_attribute)
          create(:custom_attribute_definition, account: account, attribute_key: 'email_compra', attribute_display_name: 'E-mail da compra',
                                               attribute_display_type: :text, attribute_model: :contact_attribute)
          create(:custom_attribute_definition, attribute_key: 'de_outra_conta', attribute_model: :conversation_attribute)
        end

        let(:posted_actions) do
          {
            private_note: { enabled: '1' },
            set_attribute: { enabled: '1', conversation_attributes: ['', 'motivo'], contact_attributes: ['', 'email_compra'] },
            update_contact: { enabled: '1', fields: ['', 'email'] },
            set_priority: { enabled: '1', priorities: ['', 'urgent', 'high'] }
          }
        end

        it 'creates a version with the actions and their checked lists' do
          create_version(team_id: team.id, display_name: 'Clara', tools: posted_actions)

          version = AutomatoAgents::AgentVersion.sole
          expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{version.id}")
          expect(version.tools).to eq(
            'private_note' => { 'enabled' => true },
            'set_attribute' => { 'enabled' => true, 'conversation_attributes' => ['motivo'], 'contact_attributes' => ['email_compra'] },
            'update_contact' => { 'enabled' => true, 'fields' => ['email'] },
            'set_priority' => { 'enabled' => true, 'priorities' => %w[urgent high] }
          )
        end

        it 'shows the actions of a version' do
          create_version(team_id: team.id, display_name: 'Clara', tools: posted_actions)

          get "/super_admin/automato_agents/agent_versions/#{AutomatoAgents::AgentVersion.sole.id}"

          body = CGI.unescapeHTML(response.body)
          expect(body).to include('Write private note:', 'Conversation attributes: motivo', 'Contact attributes: email_compra',
                                  'Fields: Email', 'Priorities: Urgent, High')
          expect(body).to match(%r{Apply label:</span>\s*<span class="text-n-slate-11">Off})
        end

        it 'offers the attributes of the team account by model, the contact fields and the priorities' do
          get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"

          body = CGI.unescapeHTML(response.body)
          expect(body).to include('Motivo (motivo, list)', 'E-mail da compra (email_compra, text)')
          expect(body).not_to include('de_outra_conta')
          checkbox = lambda do |tool, list, index, value|
            name = "automato_agents_agent_version[tools][#{tool}][#{list}][]"
            %(name="#{name}" id="automato_agents_agent_version_tools_#{tool}_#{list}_#{index}" value="#{value}")
          end
          expect(body).to include(
            checkbox.call('set_attribute', 'conversation_attributes', 0, 'motivo'),
            checkbox.call('set_attribute', 'contact_attributes', 0, 'email_compra'),
            checkbox.call('update_contact', 'fields', 1, 'name'),
            checkbox.call('set_priority', 'priorities', 0, 'urgent')
          )
          expect(body).not_to include('phone_number"')
        end

        it 'shows attributes of the wrong model or another account, and values out of their sets, on the form with 422' do
          create_version(team_id: team.id, display_name: 'Clara', tools: {
                           set_attribute: { enabled: '1', conversation_attributes: %w[email_compra de_outra_conta], contact_attributes: [''] },
                           update_contact: { enabled: '1', fields: ['phone_number'] },
                           set_priority: { enabled: '1', priorities: [''] }
                         })

          expect(response).to have_http_status(:unprocessable_entity)
          expect(CGI.unescapeHTML(response.body)).to include(
            'Actions have conversation attributes that are not of the account of the version: email_compra, de_outra_conta',
            'Actions have contact fields the agent cannot update: phone_number',
            'Actions need at least one priority in "Set priority" while it is on'
          )
          expect(AutomatoAgents::AgentVersion.count).to eq(0)
        end

        it 'shows actions posted out of shape on the form with 422' do
          malformed = [
            { private_note: [{ enabled: '1' }] }, { set_priority: [{ enabled: '1' }] }, { update_contact: { enabled: '1', fields: 'email' } }
          ]
          malformed.each do |tools|
            create_version(team_id: team.id, display_name: 'Clara', tools: tools)

            expect(response).to have_http_status(:unprocessable_entity), "expected #{tools.inspect} to be refused"
          end
          expect(AutomatoAgents::AgentVersion.count).to eq(0)
        end
      end

      it 'restores the actions of a version' do
        old = save_version(tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } })
        save_version

        post "/super_admin/automato_agents/agent_versions/#{old.id}/restore"

        expect(AutomatoAgents::AgentVersion.order(:id).last.tools).to eq('add_label' => { 'enabled' => true, 'labels' => ['acesso'] })
      end
    end

    describe 'human handoff rules' do
      let(:chatwoot_team) { create(:team, account: account, name: 'Financeiro') }
      let(:human_agent) { create(:user, account: account, name: 'Bia Atendente') }
      # pt-BR in the Super Admin too (it does not switch the locale), since it is saved for the customer
      let(:default_message) { 'Certo! Vou te passar para uma pessoa da nossa equipe, que vai continuar o seu atendimento por aqui.' }

      let(:posted_rules) do
        {
          human_request: { enabled: '1', message: ' Já te passo para a equipe. ', destination: "agent:#{human_agent.id}" },
          unknown_answer: { enabled: '1', message: 'Vou chamar a equipe.', destination: "team:#{chatwoot_team.id}", after: '3' },
          sensitive_topics: { enabled: '0', message: '', destination: 'none', topics: "Cancelamento\r\n\r\n Procon \r\n" },
          outside_hours: { enabled: '1', message: 'Fora do horário: amanhã te respondemos.' }
        }
      end

      let(:stored_rules) do
        {
          'human_request' => { 'enabled' => true, 'message' => 'Já te passo para a equipe.',
                               'destination' => { 'type' => 'agent', 'id' => human_agent.id } },
          'unknown_answer' => { 'enabled' => true, 'message' => 'Vou chamar a equipe.', 'after' => 3,
                                'destination' => { 'type' => 'team', 'id' => chatwoot_team.id } },
          'sensitive_topics' => { 'enabled' => false, 'destination' => { 'type' => 'none' }, 'topics' => %w[Cancelamento Procon] },
          'outside_hours' => { 'enabled' => true, 'message' => 'Fora do horário: amanhã te respondemos.' }
        }
      end

      before do
        inbox = create(:inbox, account: account)
        create(:automato_agents_team_inbox, team: team, inbox: inbox)
        create(:inbox_member, inbox: inbox, user: human_agent)
      end

      it 'creates a version with the rules of the structured fields' do
        create_version(team_id: team.id, display_name: 'Clara', handoff_rules: posted_rules)

        version = AutomatoAgents::AgentVersion.sole
        expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{version.id}")
        expect(version.handoff_rules).to eq(stored_rules)
      end

      it 'shows the rules of a version readably' do
        version = save_version(handoff_rules: stored_rules)

        get "/super_admin/automato_agents/agent_versions/#{version.id}"

        body = CGI.unescapeHTML(response.body)
        expect(body).to include('Human handoff', 'Request for a person', 'Destination: Bia Atendente', 'Já te passo para a equipe.',
                                'Destination: financeiro', 'on unknown answer number 3', 'Outside working hours',
                                'Fora do horário: amanhã te respondemos.')
        expect(body).to match(%r{Sensitive topics:</span>\s*<span class="text-n-slate-11">Off})
      end

      it 'shows the default request for a person of a version saved before the rules' do
        version = save_version

        get "/super_admin/automato_agents/agent_versions/#{version.id}"

        expect(CGI.unescapeHTML(response.body)).to include(default_message)
      end

      it 'prefills the rules of the active version, offering the teams and agents of the team account' do
        save_version(handoff_rules: stored_rules)
        create(:team, account: create(:account), name: 'Time de outra conta')
        create(:user, account: account, name: 'Fora das caixas')
        create(:user, account: account, role: :administrator, name: 'Ana Administradora')

        get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"

        body = CGI.unescapeHTML(response.body)
        expect(body).to include('>Ana Administradora</option>')
        expect(body).not_to include('Fora das caixas')
        expect(body).to include('Já te passo para a equipe.', 'Fora do horário: amanhã te respondemos.', "Cancelamento\nProcon", 'value="3"',
                                "<option selected=\"selected\" value=\"agent:#{human_agent.id}\">Bia Atendente</option>",
                                "<option selected=\"selected\" value=\"team:#{chatwoot_team.id}\">financeiro</option>",
                                'No destination (general queue)')
        expect(body).not_to include('Time de outra conta')
      end

      it 'prefills the default request for a person for a team without versions, and offers no destination without a team' do
        get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"
        expect(CGI.unescapeHTML(response.body)).to include(default_message)

        get '/super_admin/automato_agents/agent_versions/new'
        expect(response.body).to include('Open this form from the team page')
        expect(response.body).not_to include('value="team:')
      end

      it 'shows invalid rules on the form with 422: a rule on without message, or a destination of another account' do
        other_team = create(:team, account: create(:account))
        rules = posted_rules.merge(human_request: { enabled: '1', message: '', destination: "team:#{other_team.id}" })

        create_version(team_id: team.id, display_name: 'Clara', handoff_rules: rules)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(CGI.unescapeHTML(response.body)).to include(
          'Human handoff needs the message of "Request for a person" while the rule is on',
          'Human handoff must send "Request for a person" to a team of the account of the version'
        )
        expect(AutomatoAgents::AgentVersion.count).to eq(0)
      end

      it 'shows a rule posted out of shape on the form with 422' do
        create_version(team_id: team.id, display_name: 'Clara', handoff_rules: { human_request: [{ enabled: '1' }] })

        expect(response).to have_http_status(:unprocessable_entity)
        expect(AutomatoAgents::AgentVersion.count).to eq(0)
      end

      it 'restores the rules of a version' do
        old = save_version(handoff_rules: stored_rules)
        save_version

        post "/super_admin/automato_agents/agent_versions/#{old.id}/restore"

        expect(AutomatoAgents::AgentVersion.order(:id).last.handoff_rules).to eq(stored_rules)
      end

      it 'shows why a version whose destination left the account cannot be restored' do
        old = save_version(handoff_rules: stored_rules)
        chatwoot_team.destroy!

        post "/super_admin/automato_agents/agent_versions/#{old.id}/restore"

        expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{old.id}")
        expect(flash[:error]).to include('This version cannot be restored as it is',
                                         'must send &quot;Unknown answer&quot; to a team of the account of the version')
        expect(AutomatoAgents::AgentVersion.count).to eq(1)
      end
    end

    describe 'form procedure' do
      let(:chatwoot_team) { create(:team, account: account, name: 'Diana') }
      let(:procedures) do
        data = JSON.parse(Rails.root.join('docs/fork/agentes/exemplos/filtro-inicial-bettina.json').read)
        data.first['on_complete']['handoff']['destination'] = { 'type' => 'team', 'id' => chatwoot_team.id }
        data
      end

      before do
        %w[acesso pagamento cancelamento conteudo compra].each { |title| create(:label, account: account, title: title) }
      end

      it 'creates a version with the procedure typed as JSON' do
        create_version(team_id: team.id, display_name: 'Ana', procedures: JSON.pretty_generate(procedures))

        version = AutomatoAgents::AgentVersion.sole
        expect(response).to redirect_to("/super_admin/automato_agents/agent_versions/#{version.id}")
        expect(version.procedures).to eq(procedures)
      end

      it 'creates a version without a procedure from a blank text' do
        create_version(team_id: team.id, display_name: 'Ana', procedures: '')

        expect(AutomatoAgents::AgentVersion.sole.procedures).to eq([])
      end

      it 'shows text that is not JSON, and a procedure out of shape, on the form with 422, keeping the text' do
        create_version(team_id: team.id, display_name: 'Ana', procedures: '[{"key": "filtro",')

        expect(response).to have_http_status(:unprocessable_entity)
        body = CGI.unescapeHTML(response.body)
        expect(body).to include('Form procedure is not valid JSON: check the quotes, commas and brackets', '[{"key": "filtro",')

        procedures.first['fields'].first['type'] = 'select'
        create_version(team_id: team.id, display_name: 'Ana', procedures: procedures.to_json)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(CGI.unescapeHTML(response.body)).to include('Form procedure at [0].fields[0].type: must be one of: email, phone, cpf, text, choice')
        expect(AutomatoAgents::AgentVersion.count).to eq(0)
      end

      it 'shows the procedure of a version readably' do
        version = save_version(procedures: procedures)

        get "/super_admin/automato_agents/agent_versions/#{version.id}"

        body = CGI.unescapeHTML(response.body)
        expect(body).to include(
          'Filtro inicial', 'E-mail de compra', 'Motivo do contato', 'Cancelamento ou reembolso (cancelamento)', 'up to 300 characters',
          'Label by option of "motivo"', 'financeiro → pagamento', 'outro → no label', 'Priority by option of "motivo"', 'cancelamento → High',
          'E-mail of the contact from "email"', 'Primeiro contato em: {{primeiro_contato}}', "Handoff to: #{chatwoot_team.name}, with the message:",
          'Obrigada, anotei tudo!'
        )
      end

      it 'prefills the procedure of the active version as JSON and restores it' do
        old = save_version(procedures: procedures)
        save_version

        get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"
        expect(response.body).to include('name="automato_agents_agent_version[procedures]"')
        expect(response.body).not_to include('filtro_inicial')

        post "/super_admin/automato_agents/agent_versions/#{old.id}/restore"
        expect(AutomatoAgents::AgentVersion.order(:id).last.procedures).to eq(procedures)

        get "/super_admin/automato_agents/agent_versions/new?team_id=#{team.id}"
        expect(CGI.unescapeHTML(response.body)).to include('"key": "filtro_inicial"')
      end
    end

    it 'lists the versions in the navigation' do
      get '/super_admin/automato_agents/agent_versions'

      expect(response.body).to include('i-lucide-history', 'Agent versions')
    end
  end
end
