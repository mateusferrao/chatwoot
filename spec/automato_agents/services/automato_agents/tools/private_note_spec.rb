require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::PrivateNote do
  let(:account) { create(:account) }
  let(:agent_bot) { create(:agent_bot, account: account, name: 'Clara') }
  let(:team) { create(:automato_agents_team, account: account, agent_bot: agent_bot) }
  let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:contact_inbox) { create(:contact_inbox, inbox: channel.inbox, source_id: '5511999990000') }
  let(:conversation) { create(:conversation, account: account, inbox: channel.inbox, contact_inbox: contact_inbox) }
  let(:run) { AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: Time.current) }
  let(:config) { AutomatoAgents::AgentTools.new('private_note' => { 'enabled' => true }) }
  let(:tool) { described_class.new(run: run, conversation: conversation, simulated: false, config: config) }
  let(:note) { "E-mail: ana@exemplo.com\nMotivo: reembolso\nResumo: pediu o reembolso da compra de ontem." }

  def call_tool(arguments)
    tool.execute(nil, **arguments)
  end

  def tool_step
    run.steps.where(kind: 'tool_call').sole
  end

  it 'is offered to the model by its pt-BR name, with the size limit in the parameter description' do
    expect(tool.name).to eq('escrever_nota_interna')
    expect(tool).to be_available
    expect(tool.parameters_schema).to eq(
      'type' => 'object',
      'properties' => { 'nota' => { 'type' => 'string', 'description' => 'O texto da nota, com até 2000 caracteres.' } },
      'required' => ['nota'],
      'additionalProperties' => false
    )
  end

  it 'writes a private message of the team bot in the conversation and records the call' do
    expect(call_tool(nota: "  #{note}  ")).to eq('Nota interna escrita.')

    message = conversation.messages.sole
    expect(message).to have_attributes(
      private: true, message_type: 'outgoing', sender: agent_bot, content: note, account_id: account.id, inbox_id: channel.inbox.id
    )
    expect(tool_step).to have_attributes(
      name: 'escrever_nota_interna', input: { 'nota' => "  #{note}  " },
      output: { 'status' => 'written', 'chars' => note.length }, duration_ms: be >= 0
    )
  end

  it 'never sends the note to WhatsApp, inside the reply window too' do
    create(:message, account: account, inbox: channel.inbox, conversation: conversation, message_type: :incoming, content: 'Oi')
    send_stub = stub_request(:post, %r{graph\.facebook\.com/.*/messages})
                .to_return(status: 200, body: { messages: [{ id: 'wamid.1' }] }.to_json, headers: { 'Content-Type' => 'application/json' })

    expect do
      perform_enqueued_jobs(only: SendReplyJob) { call_tool(nota: note) }
    end.to have_performed_job(SendReplyJob).once

    expect(send_stub).not_to have_been_requested
    expect(conversation.messages.where(private: true).sole.source_id).to be_nil
  end

  it 'writes nothing for a blank note or one over the limit, telling the model why' do
    long_note = 'a' * (described_class::MAX_CHARS + 1)

    expect(call_tool(nota: '   ')).to eq('Nota vazia: nada foi escrito.')
    expect(call_tool(texto: note)).to eq('Nota vazia: nada foi escrito.')
    expect(call_tool(nota: long_note)).to eq('Nota longa demais (2001 caracteres): nada foi escrito. Escreva de novo com até 2000 caracteres.')

    expect(conversation.messages).to be_empty
    expect(run.steps.map(&:output)).to eq([{ 'status' => 'blank' }, { 'status' => 'blank' }, { 'status' => 'too_long', 'chars' => 2001 }])
  end

  it 'writes a note of exactly the limit' do
    call_tool(nota: 'a' * described_class::MAX_CHARS)

    expect(conversation.messages.sole.content.length).to eq(described_class::MAX_CHARS)
  end

  context 'when simulated (the playground)' do
    let(:session) { create(:automato_agents_playground_session, team: team) }
    let(:run) do
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
    end
    let(:tool) { described_class.new(run: run, conversation: nil, simulated: true, config: config) }

    it 'checks the note and records the call as simulated, writing nothing' do
      expect { expect(call_tool(nota: note)).to eq('Nota interna escrita.') }.not_to change(Message, :count)

      expect(tool_step.output).to eq('status' => 'written', 'chars' => note.length, 'simulated' => true)
    end
  end

  it 'records an unexpected error and raises it' do
    allow(AutomatoAgents::Chatwoot::Replier).to receive(:write_private_note).and_raise(ActiveRecord::ActiveRecordError, 'note write failed')

    expect { call_tool(nota: note) }.to raise_error(ActiveRecord::ActiveRecordError, 'note write failed')

    expect(tool_step.output).to eq('error' => 'ActiveRecord::ActiveRecordError', 'message' => 'note write failed')
  end
end
