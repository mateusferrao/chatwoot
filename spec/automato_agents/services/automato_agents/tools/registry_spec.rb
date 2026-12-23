require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::Registry do
  let(:team) { create(:automato_agents_team) }
  let(:conversation) { create(:conversation, account: team.account) }
  let(:run) do
    AutomatoAgents::Run.create!(account: team.account, team: team, conversation: conversation, status: 'running', started_at: Time.current)
  end

  let(:customer_text) { AutomatoAgents::Tools::CustomerText.new { [] } }

  before do
    create(:label, account: team.account, title: 'acesso')
  end

  def tools_of(version, simulated: false)
    described_class.for(version, run: run, simulated: simulated, customer_text: customer_text)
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

  describe 'with an open procedure' do
    let(:on_complete) { { 'handoff' => { 'message' => 'Passei.', 'destination' => { 'type' => 'none' } } } }
    let(:version) do
      procedure = {
        'key' => 'filtro', 'name' => 'Filtro', 'start' => 'Sempre',
        'fields' => [{ 'key' => 'email', 'label' => 'E-mail', 'question' => 'E-mail?', 'type' => 'email' }],
        'on_complete' => on_complete
      }
      create(:automato_agents_agent_version, team: team, procedures: [procedure], tools: { 'private_note' => { 'enabled' => true } })
    end
    let(:session) { create(:automato_agents_playground_session, team: team, agent_version: version) }
    let(:progress) { AutomatoAgents::Procedures::Progress.new(AutomatoAgents::Procedure.of(version), session) }

    def tool_classes
      described_class.for(version, run: run, simulated: false, customer_text: customer_text, procedure: progress).map(&:class)
    end

    it 'keeps the private note of the model when the procedure writes no note' do
      expect(tool_classes).to contain_exactly(AutomatoAgents::Tools::PrivateNote, AutomatoAgents::Tools::RecordField)
    end

    context 'when the procedure writes its own note' do
      let(:on_complete) do
        { 'note_template' => 'E-mail: {{email}}', 'handoff' => { 'message' => 'Passei.', 'destination' => { 'type' => 'none' } } }
      end

      it 'leaves out the private note of the model' do
        expect(tool_classes).to eq([AutomatoAgents::Tools::RecordField])
      end
    end
  end

  it 'leaves out apply label once none of its labels is left in the account' do
    version = create(:automato_agents_agent_version, team: team, tools: { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } })
    Label.find_by!(account: team.account, title: 'acesso').destroy!

    expect(tools_of(version)).to eq([])
  end

  it 'builds every tool on in the version, in a fixed order, leaving out the ones with nothing left to do' do
    create(:custom_attribute_definition, account: team.account, attribute_key: 'motivo', attribute_model: :conversation_attribute)
    version = create(
      :automato_agents_agent_version,
      team: team,
      tools: {
        'set_priority' => { 'enabled' => true, 'priorities' => ['urgent'] },
        'update_contact' => { 'enabled' => true, 'fields' => ['email'] },
        'set_attribute' => { 'enabled' => true, 'conversation_attributes' => ['motivo'], 'contact_attributes' => [] },
        'private_note' => { 'enabled' => true },
        'add_label' => { 'enabled' => true, 'labels' => ['acesso'] }
      }
    )

    expect(tools_of(version).map(&:name)).to eq(%w[aplicar_etiqueta escrever_nota_interna definir_atributo atualizar_contato definir_prioridade])

    CustomAttributeDefinition.find_by!(attribute_key: 'motivo').destroy!
    expect(tools_of(version).map(&:name)).to eq(%w[aplicar_etiqueta escrever_nota_interna atualizar_contato definir_prioridade])
  end

  it 'tells the key of a tool by the name the model calls it by' do
    expect(described_class.key_of('aplicar_etiqueta')).to eq('add_label')
    expect(described_class.key_of('escrever_nota_interna')).to eq('private_note')
    expect(described_class.key_of('definir_atributo')).to eq('set_attribute')
    expect(described_class.key_of('atualizar_contato')).to eq('update_contact')
    expect(described_class.key_of('definir_prioridade')).to eq('set_priority')
    expect(described_class.key_of('outra')).to be_nil
  end
end
