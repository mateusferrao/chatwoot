require 'rails_helper'

RSpec.describe AutomatoAgents::ReconcileJob do
  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:agent_bot) { team.reload.agent_bot }
  let(:fallback_message) { 'Vou te passar para alguém da nossa equipe.' }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact_inbox: create(:contact_inbox, inbox: inbox)).reload }

  before do
    create(:automato_agents_team_inbox, team: team, inbox: inbox)
    create(:automato_agents_account_setting, account: account, enabled: true, fallback_message: fallback_message)
    team.update!(enabled: true)
  end

  def customer_message(created_at:)
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming,
                     content: 'Oi', created_at: created_at)
  end

  def bot_replies
    conversation.messages.outgoing.where(sender: agent_bot)
  end

  it 'runs on a queue of the main Sidekiq, so it works while the agents service is down' do
    expect(described_class.new.queue_name).to eq('scheduled_jobs')
  end

  describe 'stuck knowledge sources' do
    def source_with(status:, updated_at:)
      travel_to(updated_at) { create(:automato_agents_knowledge_source, team: team).tap { |source| source.update!(status: status) } }
    end

    it 'fails a source processing for longer than the limit, telling the operator to reprocess it' do
      stuck = source_with(status: 'processing', updated_at: 16.minutes.ago)
      running = source_with(status: 'processing', updated_at: 14.minutes.ago)
      queued = source_with(status: 'pending', updated_at: 1.hour.ago)

      described_class.perform_now

      expect(stuck.reload.status).to eq('failed')
      expect(stuck.error_message).to include('Reprocess')
      expect([running.reload.status, queued.reload.status]).to eq(%w[processing pending])
    end

    it 'fails only a bounded batch of stuck sources a run' do
      stub_const("#{described_class}::STUCK_SOURCES_PER_RUN", 2)
      sources = Array.new(3) { source_with(status: 'processing', updated_at: 1.hour.ago) }

      described_class.perform_now

      expect(sources.map { |source| source.reload.status }.tally).to eq('failed' => 2, 'processing' => 1)
    end
  end

  describe 'stalled conversations' do
    it 'hands off a conversation whose customer waited too long without an answer, with the fallback message' do
      expect(conversation).to have_attributes(status: 'pending', assignee_agent_bot_id: agent_bot.id)
      waiting = customer_message(created_at: 6.minutes.ago)

      described_class.perform_now

      expect(bot_replies.map(&:content)).to eq([fallback_message])
      marker = bot_replies.sole.content_attributes['automato_agents']
      expect(marker).to include('answered_through' => waiting.id)
      expect(conversation.reload.status).to eq('open')
    end

    it 'leaves a conversation whose customer is waiting less than the limit (its turn may still run)' do
      customer_message(created_at: 1.minute.ago)

      described_class.perform_now

      expect(bot_replies).to be_empty
      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: agent_bot.id)
    end

    it 'leaves a conversation the bot already answered' do
      waiting = customer_message(created_at: 6.minutes.ago)
      AutomatoAgents::Chatwoot::Replier.send_text(
        conversation: conversation, agent_bot: agent_bot, content: 'Oi! Como posso ajudar?',
        content_attributes: AutomatoAgents::Chatwoot::ReplyMarker.content_attributes(run_id: nil, answered_through: waiting.id)
      )

      described_class.perform_now

      expect(bot_replies.count).to eq(1)
      expect(conversation.reload.status).to eq('pending')
    end

    it 'hands off the stalled conversations of a disabled team too' do
      customer_message(created_at: 6.minutes.ago)
      AutomatoAgents::AccountSetting.find_by!(account: account).update!(enabled: false)

      described_class.perform_now

      expect(conversation.reload.status).to eq('open')
    end

    it 'keeps handing off the other conversations when one fails' do
      customer_message(created_at: 6.minutes.ago)
      other = create(:conversation, account: account, inbox: inbox, contact_inbox: create(:contact_inbox, inbox: inbox)).reload
      create(:message, account: account, inbox: inbox, conversation: other, message_type: :incoming, content: 'Oi', created_at: 6.minutes.ago)
      allow(AutomatoAgents::Chatwoot::UnansweredMessages).to receive(:of).and_call_original
      allow(AutomatoAgents::Chatwoot::UnansweredMessages).to receive(:of)
        .with(have_attributes(id: conversation.id), anything)
        .and_raise(ActiveRecord::ActiveRecordError, 'boom')

      described_class.perform_now

      expect(other.reload.status).to eq('open')
      expect(conversation.reload.status).to eq('pending')
    end
  end

  describe 'abandoned runs' do
    def create_run(started_at:)
      AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: started_at)
    end

    it 'closes a run left running past the limit as failed and keeps a recent one running' do
      abandoned = create_run(started_at: 11.minutes.ago)
      live = create_run(started_at: 1.minute.ago)

      described_class.perform_now

      expect(abandoned.reload).to have_attributes(status: 'failed', error_class: 'Abandoned')
      expect(abandoned.finished_at).to be_present
      expect(live.reload.status).to eq('running')
    end

    it 'closes an abandoned playground run as failed without handing anything off, so the session takes messages again' do
      session = create(:automato_agents_playground_session, team: team)
      message = session.messages.create!(role: 'customer', content: 'Oi')
      abandoned = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running',
                                              trigger_message_id: message.id, started_at: 11.minutes.ago)

      expect { described_class.perform_now }.not_to change(Message, :count)

      expect(abandoned.reload).to have_attributes(status: 'failed', error_class: 'Abandoned')
      expect(session.reload).to be_accepts_messages
    end
  end
end
