require 'rails_helper'

RSpec.describe AutomatoAgents::Agents::RoundGuard do
  let(:team) { create(:automato_agents_team) }
  let(:deadline) { AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE }
  let(:run) do
    AutomatoAgents::Run.create!(account: team.account, team: team, conversation: create(:conversation, account: team.account),
                                status: 'running', started_at: Time.current)
  end
  let(:guard) { described_class.new(run) }

  # the run starts on a whole second, which travel_to keeps
  before { freeze_time }

  it 'lets tool calls and requests through before the deadline' do
    travel_to(run.started_at + deadline - 1)

    expect { 3.times { guard.before_request! } }.not_to raise_error
    expect { guard.before_tool_call! }.not_to raise_error
  end

  it 'stops tool calls and every request after the first once the deadline has passed' do
    guard.before_request!
    travel_to(run.started_at + deadline)

    expect { guard.before_tool_call! }.to raise_error(AutomatoAgents::Agents::ToolRoundsDeadlineError)
    expect { guard.before_request! }.to raise_error(AutomatoAgents::Agents::ToolRoundsDeadlineError)
  end

  it 'always lets the first request through' do
    travel_to(run.started_at + deadline + 60)

    expect { guard.before_request! }.not_to raise_error
  end

  it 'raises the first recording failure on any later tool call or request' do
    first = ActiveRecord::ActiveRecordError.new('ledger write failed')
    guard.before_request!
    guard.recording_failed!(first)
    guard.recording_failed!(StandardError.new('later'))

    expect(guard.recording_error).to be(first)
    expect { guard.before_tool_call! }.to raise_error(first)
    expect { guard.before_request! }.to raise_error(first)
  end

  it 'lets the final answer start until its own deadline, after the tool rounds deadline' do
    final_deadline = AutomatoAgents::Agents::Execution::FINAL_ANSWER_DEADLINE
    guard.before_request!
    travel_to(run.started_at + deadline)
    guard.final_answer!

    expect { guard.before_request! }.not_to raise_error
    travel_to(run.started_at + final_deadline)
    expect { guard.before_request! }.to raise_error(AutomatoAgents::Agents::ToolRoundsDeadlineError)
  end

  describe 'tool calls that do nothing new' do
    # A model response recorded as the run would: its llm_call step, then a tool_call step per
    # call ([name, input, output]).
    def response(*calls)
      run.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite')
      calls.each { |name, input, output| run.add_step!(kind: 'tool_call', name: name, input: input, output: output) }
    end

    def label_call(label, status)
      ['aplicar_etiqueta', { 'etiqueta' => label }, { 'status' => status }]
    end

    def next_request
      guard.before_request!
    end

    before { guard.before_request! }

    it 'goes on after one response that did nothing new' do
      response(label_call('acesso', 'already_present'))

      expect { next_request }.not_to raise_error
    end

    it 'stops after two responses in a row that did nothing new' do
      response(label_call('acesso', 'already_present'))
      next_request
      response(label_call('pagamento', 'invalid'))

      expect { next_request }.to raise_error(AutomatoAgents::Agents::NoProgressSignal)
    end

    it 'goes on while the responses in between do something' do
      [label_call('outra', 'invalid'), label_call('acesso', 'applied'), label_call('pagamento', 'invalid')].each do |call|
        response(call)
        expect { next_request }.not_to raise_error
      end
    end

    it 'stops on a call repeated after it did nothing in the turn, compared as the tool normalizes it' do
      response(label_call('outra', 'invalid'))
      next_request
      response(label_call('acesso', 'applied'))
      next_request
      response(label_call(' OUTRA ', 'invalid'))

      expect { next_request }.to raise_error(AutomatoAgents::Agents::NoProgressSignal)
    end

    it 'stops on a refusal of a procedure field already refused in the turn' do
      response(['registrar_campo', { 'campo' => 'email', 'valor' => 'x' }, { 'status' => 'retry', 'repeated' => true }])

      expect { next_request }.to raise_error(AutomatoAgents::Agents::NoProgressSignal)
    end

    it 'goes on when a response mixes a repeated refusal with a field recorded' do
      response(['registrar_campo', { 'campo' => 'email', 'valor' => 'x' }, { 'status' => 'retry', 'repeated' => true }],
               ['registrar_campo', { 'campo' => 'motivo', 'valor' => 'acesso' }, { 'status' => 'valid' }])

      expect { next_request }.not_to raise_error
    end

    it 'counts a tool the agent does not have, recording it' do
      unknown = RubyLLM::ToolCall.new(id: 'call_1', name: 'default_api:aplicar_etiqueta', arguments: { 'etiqueta' => 'acesso' })
      run.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite')
      guard.before_tool_call!(unknown)
      next_request
      run.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite')
      guard.before_tool_call!(unknown)

      expect(run.steps.where(kind: 'tool_call').pluck(:name, :output).last)
        .to eq(['default_api:aplicar_etiqueta', { 'status' => 'unknown_tool' }])
      expect { next_request }.to raise_error(AutomatoAgents::Agents::NoProgressSignal)
    end

    it 'never stops the final answer' do
      response(label_call('outra', 'invalid'))
      next_request
      response(label_call('outra', 'invalid'))
      guard.final_answer!

      expect { next_request }.not_to raise_error
    end
  end

  it 'stops the request after the calls that completed the procedure, so the code completes it' do
    procedure = instance_double(AutomatoAgents::Procedures::Progress, completing?: false)
    guard = described_class.new(run, procedure: procedure)
    guard.before_request!
    allow(procedure).to receive(:completing?).and_return(true)

    expect { guard.before_tool_call! }.not_to raise_error
    expect { guard.before_request! }.to raise_error(AutomatoAgents::Agents::ProcedureCompletedSignal)
  end
end
