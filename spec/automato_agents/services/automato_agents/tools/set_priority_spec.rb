require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::SetPriority do
  let(:account) { create(:account) }
  let(:agent_bot) { create(:agent_bot, account: account, name: 'Clara') }
  let(:team) { create(:automato_agents_team, account: account, agent_bot: agent_bot) }
  let(:conversation) { create(:conversation, account: account) }
  let(:run) { AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: Time.current) }
  let(:config) { AutomatoAgents::AgentTools.new('set_priority' => { 'enabled' => true, 'priorities' => %w[urgent high] }) }
  let(:tool) { described_class.new(run: run, conversation: conversation, simulated: false, config: config) }

  before do
    # the team answers the conversation (Run#still_served?, checked before each action)
    allow(run).to receive(:still_served?).and_return(true)
  end

  def call_tool(arguments)
    tool.execute(nil, **arguments)
  end

  def last_step
    run.steps.where(kind: 'tool_call').order(:id).last
  end

  it 'is offered to the model by its pt-BR name, with the allowed Chatwoot values and their pt-BR names, highest first' do
    expect(tool.name).to eq('definir_prioridade')
    expect(tool).to be_available
    expect(tool.parameters_schema).to eq(
      'type' => 'object',
      'properties' => {
        'prioridade' => { 'type' => 'string', 'description' => 'Um destes valores, escrito exatamente assim: urgent (urgente), high (alta).' }
      },
      'required' => ['prioridade'],
      'additionalProperties' => false
    )
  end

  it 'sets an allowed priority and records the call' do
    expect(call_tool(prioridade: ' Urgent ')).to eq('Prioridade "urgent" definida.')

    expect(conversation.reload.priority).to eq('urgent')
    expect(last_step).to have_attributes(
      name: 'definir_prioridade', input: { 'prioridade' => ' Urgent ' }, output: { 'status' => 'set', 'priority' => 'urgent' }, duration_ms: be >= 0
    )
  end

  it 'records the change in the conversation as made by the team bot, restoring the current user' do
    user = create(:user, account: account)
    Current.user = user

    perform_enqueued_jobs(only: Conversations::ActivityMessageJob) { call_tool(prioridade: 'high') }

    activity = conversation.messages.activity.sole
    expect(activity.content).to eq('Clara set the priority to high')
    expect(Current.user).to eq(user)
  ensure
    Current.reset
  end

  it 'sets nothing for a priority out of the list, telling the model the valid ones' do
    message = 'Prioridade inválida: nada foi definido. Use um destes valores, escrito exatamente assim: urgent (urgente), high (alta).'
    %w[low urgente alta].each do |priority|
      expect(call_tool(prioridade: priority)).to eq(message)
    end

    expect(conversation.reload.priority).to be_nil
    expect(run.steps.map(&:output)).to all(eq('status' => 'invalid'))
  end

  it 'does not set again the priority the conversation has' do
    conversation.update!(priority: 'urgent')

    expect(call_tool(prioridade: 'urgent')).to eq('A conversa já tem a prioridade "urgent".')
    expect(last_step.output).to eq('status' => 'already_present', 'priority' => 'urgent')
  end

  context 'when simulated (the playground)' do
    let(:session) { create(:automato_agents_playground_session, team: team) }
    let(:run) do
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
    end
    let(:tool) { described_class.new(run: run, conversation: nil, simulated: true, config: config) }

    it 'checks the priority and records the call as simulated, setting nothing' do
      expect(call_tool(prioridade: 'high')).to eq('Prioridade "high" definida.')

      expect(last_step.output).to eq('status' => 'set', 'priority' => 'high', 'simulated' => true)
      expect(conversation.reload.priority).to be_nil
    end
  end

  it 'restores the current user after an unexpected error, recording it and raising it' do
    user = create(:user, account: account)
    Current.user = user
    allow(conversation).to receive(:update!) do
      expect(Current.user).to eq(agent_bot)
      raise ActiveRecord::ActiveRecordError, 'priority write failed'
    end

    expect { call_tool(prioridade: 'high') }.to raise_error(ActiveRecord::ActiveRecordError, 'priority write failed')

    expect(last_step.output).to eq('error' => 'ActiveRecord::ActiveRecordError', 'message' => 'priority write failed')
    expect(Current.user).to eq(user)
  ensure
    Current.reset
  end

  it 'sets nothing once a person took over the conversation in the middle of the turn' do
    allow(run).to receive(:still_served?).and_return(false)

    expect(call_tool(prioridade: 'urgent')).to start_with('Uma pessoa da equipe assumiu a conversa')

    expect(conversation.reload.priority).to be_nil
    expect(last_step.output).to eq('status' => 'not_served')
  end
end
