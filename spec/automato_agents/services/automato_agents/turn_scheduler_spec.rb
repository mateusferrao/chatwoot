require 'rails_helper'

RSpec.describe AutomatoAgents::TurnScheduler do
  let(:conversation) { create(:conversation) }
  let(:token_key) { "AUTOMATO_AGENTS::TURN_TOKEN::#{conversation.id}" }

  after do
    Redis::Alfred.delete(token_key)
  end

  describe '.schedule' do
    it 'stores a random token for the conversation that expires in 600 seconds' do
      described_class.schedule(conversation)

      expect(Redis::Alfred.get(token_key)).to be_present
      expect(Redis::Alfred.ttl(token_key)).to be_within(2).of(600)
    end

    it 'enqueues the turn job on the automato_agents queue 8 seconds later by default, without a setting' do
      freeze_time do
        described_class.schedule(conversation)

        expect(AutomatoAgents::TurnJob).to have_been_enqueued
          .with(conversation.id, Redis::Alfred.get(token_key))
          .on_queue('automato_agents')
          .at(8.seconds.from_now)
      end
    end

    it 'waits the debounce of the conversation account' do
      create(:automato_agents_account_setting, account: conversation.account, debounce_seconds: 15)

      freeze_time do
        described_class.schedule(conversation)

        expect(AutomatoAgents::TurnJob).to have_been_enqueued
          .with(conversation.id, Redis::Alfred.get(token_key))
          .at(15.seconds.from_now)
      end
    end

    it 'reads the debounce with a single query' do
      loaded = Conversation.find(conversation.id)
      queries = []
      callback = lambda do |_name, _started, _finished, _id, payload|
        queries << payload[:sql] unless payload[:name] == 'SCHEMA' || payload[:cached]
      end

      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { described_class.schedule(loaded) }

      expect(queries.size).to eq(1)
      expect(queries.first).to include('automato_agents_account_settings')
    end

    it 'keeps the token alive longer than the longest debounce' do
      expect(described_class::TOKEN_TTL).to be > 60
    end

    it 'replaces the token on every call so only the latest job stays current' do
      described_class.schedule(conversation)
      first_token = Redis::Alfred.get(token_key)

      described_class.schedule(conversation)

      expect(Redis::Alfred.get(token_key)).not_to eq(first_token)
      expect(AutomatoAgents::TurnJob).to have_been_enqueued.with(conversation.id, first_token)
      expect(AutomatoAgents::TurnJob).to have_been_enqueued.with(conversation.id, Redis::Alfred.get(token_key))
    end
  end
end
