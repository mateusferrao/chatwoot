require 'rails_helper'

# The Super Admin screens of the module name their resources in i18n, not by the raw resource name
# ("automato agents/team") of the core templates.
RSpec.describe 'Super Admin automato agents resource names', type: :request do
  let(:super_admin) { create(:super_admin) }
  let(:team) { create(:automato_agents_team) }

  before do
    sign_in(super_admin, scope: :super_admin)
  end

  it 'counts the records of each list and names its New button' do
    create(:automato_agents_agent_version, team: team)
    create(:automato_agents_agent_version, team: team)
    expected = {
      'teams' => ['1 agent team', 'New agent team'],
      'agent_versions' => ['2 agent versions', 'New agent version'],
      'account_settings' => ['0 AI agents accounts', 'New AI agents account'],
      'knowledge_sources' => ['0 knowledge sources', 'New knowledge source'],
      'playground_sessions' => ['0 playground sessions', 'New playground session']
    }

    expected.each do |resource, texts|
      get "/super_admin/automato_agents/#{resource}"

      expect(response).to have_http_status(:success)
      expect(response.body).to include(*texts)
      expect(response.body).not_to include('automato agents/')
    end
  end

  it 'titles the new pages' do
    expected = {
      'teams' => 'New agent team',
      'agent_versions' => 'New agent version',
      'account_settings' => 'New AI agents account',
      'knowledge_sources' => 'New knowledge source'
    }

    expected.each do |resource, title|
      get "/super_admin/automato_agents/#{resource}/new"

      expect(response).to have_http_status(:success)
      expect(response.body).to include(title)
      expect(response.body).not_to include('automato agents/')
    end
  end
end
