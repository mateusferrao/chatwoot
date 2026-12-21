require 'rails_helper'

RSpec.describe AutomatoAgents::Run do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:run) { described_class.create!(account: account, team: team, conversation: conversation, status: 'running') }

  it 'only accepts the documented statuses' do
    expect(described_class.new(account: account, team: team, conversation: conversation, status: 'done')).to be_invalid
    expect(run).to be_valid
  end

  it 'belongs to exactly one of a conversation or a playground session' do
    session = create(:automato_agents_playground_session, team: team)

    expect(described_class.new(account: account, team: team, playground_session: session, status: 'running')).to be_valid
    neither = described_class.new(account: account, team: team, status: 'running')
    both = described_class.new(account: account, team: team, conversation: conversation, playground_session: session, status: 'running')
    expect([neither, both]).to all(be_invalid)
    expect(neither.errors[:base]).to eq(['A turn belongs to a conversation or to a playground session (exactly one)'])
  end

  describe '#add_step!' do
    it 'appends steps in position order' do
      run.add_step!(kind: 'llm_call', name: 'x/model')
      run.add_step!(kind: 'message_sent')

      expect(run.steps.reload.map { |step| [step.position, step.kind] }).to eq([[1, 'llm_call'], [2, 'message_sent']])
    end

    it 'rejects undocumented kinds' do
      expect { run.add_step!(kind: 'thinking') }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe 'deletion' do
    it 'is removed with its steps when the conversation is deleted, keeping the usage entries' do
      run.add_step!(kind: 'error')
      entry = create(:automato_agents_usage_entry, account: account, run: run)

      conversation.delete

      expect(described_class.exists?(run.id)).to be(false)
      expect(AutomatoAgents::Step.where(run_id: run.id)).to be_empty
      expect(entry.reload.run_id).to be_nil
    end
  end
end
