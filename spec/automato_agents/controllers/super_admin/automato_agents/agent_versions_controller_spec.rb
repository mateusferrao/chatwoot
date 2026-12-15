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

    it 'shows the default agent on the page of a team without versions' do
      get "/super_admin/automato_agents/teams/#{team.id}"

      expect(response.body).to include('Default agent (no saved version)')
    end

    it 'lists the versions in the navigation' do
      get '/super_admin/automato_agents/agent_versions'

      expect(response.body).to include('i-lucide-history', 'Agent versions')
    end
  end
end
