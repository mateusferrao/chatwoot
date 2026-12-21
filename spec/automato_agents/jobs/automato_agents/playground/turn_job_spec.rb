require 'rails_helper'

RSpec.describe AutomatoAgents::Playground::TurnJob do
  let(:session) { create(:automato_agents_playground_session) }
  let(:lock_key) { "AUTOMATO_AGENTS::PLAYGROUND_TURN_LOCK::#{session.id}" }
  let(:turn) { instance_double(AutomatoAgents::Playground::Turn, perform: nil) }

  before do
    allow(AutomatoAgents::Playground::Turn).to receive(:new).and_return(turn)
  end

  after do
    Redis::Alfred.delete(lock_key)
  end

  it 'is enqueued on the automato_agents queue, as the conversation turns' do
    expect { described_class.perform_later(session.id) }.to have_enqueued_job(described_class).on_queue('automato_agents')
  end

  it 'performs the turn of the session holding its lock for 300 seconds, and releases it afterwards' do
    lock_ttl = nil
    allow(turn).to receive(:perform) { lock_ttl = Redis::Alfred.ttl(lock_key) }

    described_class.perform_now(session.id)

    expect(AutomatoAgents::Playground::Turn).to have_received(:new).with(session)
    expect(lock_ttl).to be_within(2).of(300)
    expect(Redis::Alfred.exists?(lock_key)).to be(false)
  end

  it 'tries again later while another turn of the session holds the lock' do
    Redis::Alfred.set(lock_key, 'other-turn', ex: 300)

    expect { described_class.perform_now(session.id) }.to have_enqueued_job(described_class).with(session.id)
    expect(turn).not_to have_received(:perform)
  end

  it 'does nothing for a session that no longer exists' do
    described_class.perform_now(0)

    expect(AutomatoAgents::Playground::Turn).not_to have_received(:new)
  end
end
