require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::Registry do
  let(:team) { create(:automato_agents_team) }
  let(:conversation) { create(:conversation, account: team.account) }
  let(:run) do
    AutomatoAgents::Run.create!(account: team.account, team: team, conversation: conversation, status: 'running', started_at: Time.current)
  end

  before do
    create(:label, account: team.account, title: 'acesso')
  end

  def tools_of(version, simulated: false)
    described_class.for(version, run: run, conversation: conversation, simulated: simulated)
  end

  it 'gives no tools to the default agent nor to a version without tools on' do
    expect(tools_of(nil)).to eq([])
    expect(tools_of(create(:automato_agents_agent_version, team: team))).to eq([])
    off = create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => false, 'labels' => ['acesso'] } })
    expect(tools_of(off)).to eq([])
  end

  it 'builds the tools on in the version for the turn' do
    version = create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } })

    tools = tools_of(version)

    expect(tools.map(&:class)).to eq([AutomatoAgents::Tools::AddLabel])
    expect(tools.sole.name).to eq('aplicar_etiqueta')
  end

  it 'leaves out apply label once none of its labels is left in the account' do
    version = create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } })
    Label.find_by!(account: team.account, title: 'acesso').destroy!

    expect(tools_of(version)).to eq([])
  end

  it 'tells the key of a tool by the name the model calls it by' do
    expect(described_class.key_of('aplicar_etiqueta')).to eq('add_label')
    expect(described_class.key_of('outra')).to be_nil
  end
end
