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
end
