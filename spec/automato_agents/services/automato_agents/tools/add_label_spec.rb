require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::AddLabel do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:run) { AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: Time.current) }
  let(:config) { AutomatoAgents::AgentTools.new('add_label' => { 'enabled' => true, 'labels' => %w[acesso pagamento] }) }
  let(:tool) { described_class.new(run: run, conversation: conversation, simulated: false, config: config) }

  before do
    create(:label, account: account, title: 'acesso')
    create(:label, account: account, title: 'pagamento')
  end

  # As ai-agents calls it (Agents::ToolWrapper), with the arguments of the model.
  def call_tool(arguments)
    tool.execute(nil, **arguments)
  end

  def tool_step
    run.steps.where(kind: 'tool_call').sole
  end

  it 'is offered to the model by its pt-BR name, with the allowed labels in the parameter description' do
    expect(tool.name).to eq('aplicar_etiqueta')
    expect(tool.parameters_schema).to eq(
      'type' => 'object',
      'properties' => {
        'etiqueta' => { 'type' => 'string', 'description' => 'Uma destas etiquetas, escrita exatamente assim: acesso, pagamento.' }
      },
      'required' => ['etiqueta'],
      'additionalProperties' => false
    )
  end

  it 'applies a label of the list to the conversation, keeping the ones it has, and records the call' do
    conversation.update!(label_list: ['vip'])

    result = call_tool(etiqueta: 'acesso')

    expect(result).to eq('Etiqueta "acesso" aplicada.')
    expect(conversation.reload.label_list).to contain_exactly('vip', 'acesso')
    expect(tool_step).to have_attributes(
      name: 'aplicar_etiqueta', input: { 'etiqueta' => 'acesso' }, output: { 'status' => 'applied', 'label' => 'acesso' }, duration_ms: be >= 0
    )
  end

  it 'compares the label of the model in lowercase and without surrounding spaces' do
    call_tool(etiqueta: ' Pagamento ')

    expect(conversation.reload.label_list).to eq(['pagamento'])
    expect(tool_step.output).to eq('status' => 'applied', 'label' => 'pagamento')
  end

  it 'applies nothing for a label out of the list and tells the model the valid ones' do
    create(:label, account: account, title: 'outra')

    [{ etiqueta: 'outra' }, { etiqueta: '' }, { label: 'acesso' }].each do |arguments|
      expect(call_tool(arguments)).to eq('Etiqueta inválida: nada foi aplicado. Use uma destas, escrita exatamente assim: acesso, pagamento.')
    end

    expect(conversation.reload.label_list).to be_empty
    expect(run.steps.map(&:output)).to all(eq('status' => 'invalid'))
    expect(run.steps.first.input).to eq('etiqueta' => 'outra')
  end

  it 'does not add a label the conversation already has' do
    conversation.update!(label_list: ['acesso'])

    expect(call_tool(etiqueta: 'acesso')).to eq('A conversa já tem a etiqueta "acesso".')

    expect(conversation.reload.label_list).to eq(['acesso'])
    expect(tool_step.output).to eq('status' => 'already_present', 'label' => 'acesso')
  end

  context 'when simulated (the playground)' do
    let(:session) { create(:automato_agents_playground_session, team: team) }
    let(:run) do
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
    end
    let(:tool) { described_class.new(run: run, conversation: nil, simulated: true, config: config) }

    it 'checks the label and records the call as simulated, applying nothing' do
      expect { expect(call_tool(etiqueta: 'acesso')).to eq('Etiqueta "acesso" aplicada.') }.not_to change(ActsAsTaggableOn::Tagging, :count)

      expect(tool_step.output).to eq('status' => 'applied', 'label' => 'acesso', 'simulated' => true)
    end

    it 'records a label out of the list as invalid' do
      call_tool(etiqueta: 'outra')

      expect(tool_step.output).to eq('status' => 'invalid', 'simulated' => true)
    end
  end

  it 'records an unexpected error and raises it' do
    allow(conversation).to receive(:add_labels).and_raise(ActiveRecord::ActiveRecordError, 'labels write failed')

    expect { call_tool(etiqueta: 'acesso') }.to raise_error(ActiveRecord::ActiveRecordError, 'labels write failed')

    expect(tool_step.output).to eq('error' => 'ActiveRecord::ActiveRecordError', 'message' => 'labels write failed')
  end

  describe 'the tool rounds deadline' do
    let(:deadline) { AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE }

    # the run starts on a whole second, which travel_to keeps
    before { freeze_time }

    it 'acts until the deadline since the run started' do
      travel_to(run.started_at + deadline - 1)

      call_tool(etiqueta: 'acesso')

      expect(conversation.reload.label_list).to eq(['acesso'])
    end

    it 'applies nothing once the deadline has passed, recording the error and raising it' do
      travel_to(run.started_at + deadline)

      expect { call_tool(etiqueta: 'acesso') }.to raise_error(AutomatoAgents::Tools::DeadlineExceededError)

      expect(conversation.reload.label_list).to be_empty
      expect(tool_step.output).to include('error' => 'AutomatoAgents::Tools::DeadlineExceededError')
    end
  end
end
