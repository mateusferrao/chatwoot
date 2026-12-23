require 'rails_helper'

RSpec.describe AutomatoAgents::EventListener do
  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:contact_inbox) { create(:contact_inbox, inbox: inbox) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact_inbox: contact_inbox).reload }
  let(:token_key) { "AUTOMATO_AGENTS::TURN_TOKEN::#{conversation.id}" }

  before do
    create(:automato_agents_team_inbox, team: team, inbox: inbox)
    create(:automato_agents_account_setting, account: account, enabled: true)
    team.update!(enabled: true)
  end

  after do
    Redis::Alfred.delete(token_key)
    Redis::Alfred.delete("AUTOMATO_AGENTS::TURN_LOCK::#{conversation.id}")
  end

  # Creates the message and runs the real event pipeline: after_create_commit -> Dispatcher ->
  # EventDispatcherJob -> AsyncDispatcher#publish_event -> listeners. Turn jobs stay enqueued.
  def deliver_message(**attributes)
    target_conversation = conversation
    perform_enqueued_jobs(only: EventDispatcherJob) do
      create(:message, account: account, inbox: inbox, conversation: target_conversation, **attributes)
    end
  end

  def expect_no_turn_scheduled
    expect(AutomatoAgents::TurnJob).not_to have_been_enqueued
    expect(Redis::Alfred.get(token_key)).to be_nil
  end

  # Disabling the team or the account hands its conversations off; this restores one still
  # pending on the team bot, the state of a message that arrives in the meantime.
  def put_back_on_team_bot
    conversation.reload.update!(status: :pending, ai_assignee: team.agent_bot, waiting_since: nil)
    expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: team.agent_bot_id)
  end

  def expect_handed_off(assignee: nil)
    expect(conversation.reload).to have_attributes(status: 'open', assignee_agent_bot_id: nil, assignee: assignee)
    expect(conversation.waiting_since).to be_present
    expect_no_turn_scheduled
  end

  it 'starts with an eligible conversation pending on the team bot' do
    expect(conversation).to have_attributes(status: 'pending', assignee_agent_bot_id: team.reload.agent_bot_id)
  end

  it 'schedules a turn on the automato_agents queue for an incoming message' do
    deliver_message(message_type: :incoming, content: 'Oi')

    expect(AutomatoAgents::TurnJob).to have_been_enqueued
      .with(conversation.id, Redis::Alfred.get(token_key))
      .on_queue('automato_agents')
      .exactly(:once)
  end

  it 'runs a single turn for a burst of three incoming messages' do
    turn = instance_double(AutomatoAgents::Turn, perform: nil)
    allow(AutomatoAgents::Turn).to receive(:new).and_return(turn)

    %w[Oi tudo bem?].each { |content| deliver_message(message_type: :incoming, content: content) }
    expect(AutomatoAgents::TurnJob).to have_been_enqueued.exactly(3).times

    perform_enqueued_jobs(only: AutomatoAgents::TurnJob)

    expect(AutomatoAgents::Turn).to have_received(:new).with(conversation).once
    expect(turn).to have_received(:perform).once
  end

  # Seen in production: the customer wrote at 0 s, 0.5 s and 6.4 s. Before each message the turn
  # jobs already due run, as Sidekiq would; only the job carrying the latest token runs a turn.
  describe 'burst of messages written sentence by sentence' do
    # incoming messages each turn sees when it runs
    let(:turns) { [] }

    before do
      turn = instance_double(AutomatoAgents::Turn)
      allow(turn).to receive(:perform) { turns << conversation.messages.incoming.count }
      allow(AutomatoAgents::Turn).to receive(:new).and_return(turn)
    end

    def deliver_burst
      start = Time.current
      [0, 0.5, 6.4].each do |offset|
        travel_to(start + offset.seconds, with_usec: true)
        perform_enqueued_jobs(only: AutomatoAgents::TurnJob, at: Time.current)
        deliver_message(message_type: :incoming, content: "Mensagem em #{offset} s")
      end
      travel_to(start + 1.minute, with_usec: true)
      perform_enqueued_jobs(only: AutomatoAgents::TurnJob, at: Time.current)
    end

    it 'answers the three messages in a single turn with the default debounce of 8 seconds' do
      deliver_burst

      expect(turns).to eq([3])
    end

    it 'split the burst in two turns with the former debounce of 4 seconds' do
      AutomatoAgents::AccountSetting.find_by!(account_id: account.id).update!(debounce_seconds: 4)

      deliver_burst

      expect(turns).to eq([2, 3])
    end
  end

  describe 'ignored messages' do
    it 'ignores the outgoing message sent by the team bot itself' do
      deliver_message(message_type: :outgoing, sender: team.reload.agent_bot, content: 'Resposta do bot')

      expect_no_turn_scheduled
    end

    it 'ignores private messages' do
      deliver_message(message_type: :incoming, private: true)

      expect_no_turn_scheduled
    end

    it 'ignores messages after a human took over the conversation (open)' do
      conversation.bot_handoff!

      deliver_message(message_type: :incoming)

      expect(conversation.reload).to have_attributes(status: 'open', assignee_agent_bot_id: nil)
      expect_no_turn_scheduled
    end

    it 'ignores a message whose event is processed after the conversation was resolved' do
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming)
      conversation.resolved!

      perform_enqueued_jobs(only: EventDispatcherJob)

      expect(conversation.reload).to have_attributes(status: 'resolved', assignee_agent_bot_id: team.reload.agent_bot_id)
      expect_no_turn_scheduled
    end

    it 'ignores conversations pending on another bot' do
      other_bot = create(:agent_bot, account: account)
      conversation.update!(ai_assignee: other_bot)

      deliver_message(message_type: :incoming)

      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: other_bot.id)
      expect_no_turn_scheduled
    end

    it 'does not touch pending conversations of inboxes outside any team' do
      other_inbox = create(:inbox, account: account)
      human = create(:user, account: account)
      other_conversation = create(:conversation, account: account, inbox: other_inbox, assignee: human, status: :pending)

      perform_enqueued_jobs(only: EventDispatcherJob) do
        create(:message, account: account, inbox: other_inbox, conversation: other_conversation, message_type: :incoming)
      end

      expect(other_conversation.reload).to have_attributes(status: 'pending', assignee_id: human.id)
      expect(AutomatoAgents::TurnJob).not_to have_been_enqueued
    end
  end

  describe 'pending conversations nobody would see' do
    it 'takes a conversation reopened as pending without assignee and schedules a turn' do
      conversation.bot_handoff!
      conversation.resolved!

      deliver_message(message_type: :incoming)

      expect(conversation.reload).to have_attributes(status: 'pending', ai_assignee: team.reload.agent_bot, assignee_id: nil)
      expect(AutomatoAgents::TurnJob).to have_been_enqueued.with(conversation.id, Redis::Alfred.get(token_key))
    end

    it 'hands off a conversation reopened as pending while a human owns it' do
      human = create(:user, account: account)
      Conversations::AssignmentService.new(conversation: conversation, assignee_id: human.id).perform
      conversation.resolved!

      deliver_message(message_type: :incoming)

      expect_handed_off(assignee: human)
    end

    it 'hands off a conversation of an inbox that is no longer in a team' do
      conversation
      AutomatoAgents::TeamInbox.find_by!(inbox: inbox).destroy!

      deliver_message(message_type: :incoming)

      expect_handed_off
    end

    it 'hands off a conversation whose team was destroyed' do
      conversation
      team.destroy!

      deliver_message(message_type: :incoming)

      expect_handed_off
    end

    it 'hands off a conversation of a disabled team that is still pending on its bot' do
      conversation
      team.update!(enabled: false)
      put_back_on_team_bot

      deliver_message(message_type: :incoming)

      expect_handed_off
    end

    it 'hands off a conversation left pending without owner after the team bot was deleted' do
      conversation
      team.reload.agent_bot.destroy!
      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: nil, assignee_id: nil)

      deliver_message(message_type: :incoming)

      expect_handed_off
    end

    it 'hands off a conversation of a disabled account that is still pending on the team bot' do
      conversation
      AutomatoAgents::AccountSetting.for(account).update!(enabled: false)
      put_back_on_team_bot

      deliver_message(message_type: :incoming)

      expect_handed_off
    end
  end

  describe 'human replies pause the agent' do
    let(:human) { create(:user, account: account) }

    def human_reply(**attributes)
      deliver_message(message_type: :outgoing, sender: human, content: 'Oi, aqui é a Ana', **attributes)
    end

    def conversation_state
      AutomatoAgents::ConversationState.find_by(conversation_id: conversation.id)
    end

    def expect_turn_scheduled
      expect(AutomatoAgents::TurnJob).to have_been_enqueued.with(conversation.id, Redis::Alfred.get(token_key))
    end

    it 'pauses on a public human reply and only answers again after the agent is given back' do
      deliver_message(message_type: :incoming, content: 'Oi')
      expect_turn_scheduled
      clear_enqueued_jobs
      Redis::Alfred.delete(token_key)

      human_reply

      expect(conversation_state).to have_attributes(status: 'paused', paused_by_id: human.id, paused_at: be_present)
      expect(conversation.reload).to have_attributes(status: 'open', ai_assignee: nil, assignee_agent_bot_id: nil)

      deliver_message(message_type: :incoming, content: 'Obrigado')

      expect_no_turn_scheduled
      expect(conversation.reload).to have_attributes(status: 'open', ai_assignee: nil, assignee_agent_bot_id: nil)

      AutomatoAgents::Conversations::ResumeService.new(conversation: conversation, user: human).perform

      expect(conversation.reload).to have_attributes(status: 'pending', ai_assignee: team.reload.agent_bot)
      expect_no_turn_scheduled

      deliver_message(message_type: :incoming, content: 'Tenho mais uma dúvida')

      expect_turn_scheduled
    end

    it 'pauses on a reply sent from the native app (external echo, without sender)' do
      target_conversation = conversation
      perform_enqueued_jobs(only: EventDispatcherJob) do
        echo = build(:message, account: account, inbox: inbox, conversation: target_conversation, message_type: :outgoing,
                               content: 'Respondido pelo celular', content_attributes: { external_echo: true })
        echo.sender = nil
        echo.save!
      end

      expect(conversation_state).to have_attributes(status: 'paused', paused_by_id: nil)
      expect(conversation.reload).to have_attributes(status: 'open', assignee_agent_bot_id: nil)
    end

    it 'does not pause on a private note' do
      human_reply(private: true)

      expect(conversation_state).to be_nil
      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: team.reload.agent_bot_id)

      deliver_message(message_type: :incoming)

      expect_turn_scheduled
    end

    it 'does not pause on a reply of the team bot' do
      deliver_message(message_type: :outgoing, sender: team.reload.agent_bot, content: 'Resposta do bot')

      expect(conversation_state).to be_nil
      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: team.agent_bot_id)
    end

    it 'does not pause conversations of inboxes outside any team' do
      other_inbox = create(:inbox, account: account)
      other_conversation = create(:conversation, account: account, inbox: other_inbox)

      perform_enqueued_jobs(only: EventDispatcherJob) do
        create(:message, account: account, inbox: other_inbox, conversation: other_conversation, message_type: :outgoing, sender: human)
      end

      expect(AutomatoAgents::ConversationState.count).to eq(0)
    end

    it 'gives the conversation back to the agent when it is resolved' do
      human_reply
      perform_enqueued_jobs(only: EventDispatcherJob) { conversation.reload.resolved! }

      expect(conversation_state).to have_attributes(status: 'active', paused_at: nil, paused_by_id: nil)

      deliver_message(message_type: :incoming, content: 'Voltei')

      expect(conversation.reload).to have_attributes(status: 'pending', ai_assignee: team.reload.agent_bot)
      expect_turn_scheduled
    end

    it 'starts the count of unknown answers over when a conversation the agent was serving is resolved' do
      AutomatoAgents::ConversationState.for(conversation).update!(unknown_answers_count: 2)

      perform_enqueued_jobs(only: EventDispatcherJob) { conversation.reload.resolved! }

      expect(conversation_state).to have_attributes(status: 'active', unknown_answers_count: 0)
    end

    it 'starts the form procedure over when the conversation is resolved, as the next contact is a new service' do
      fields = { 'email' => { 'status' => 'valid', 'value' => 'ana@exemplo.com' } }
      AutomatoAgents::ConversationState.for(conversation).update!(procedure_state: { 'key' => 'filtro', 'status' => 'completed', 'fields' => fields })

      perform_enqueued_jobs(only: EventDispatcherJob) { conversation.reload.resolved! }

      expect(conversation_state.procedure_state).to eq({})
    end

    it 'hands off instead of taking over a paused conversation reopened before its resolution was processed' do
      human_reply
      conversation.reload.resolved!

      deliver_message(message_type: :incoming, content: 'Voltei')

      expect(conversation_state.status).to eq('paused')
      expect_handed_off
    end

    it 'hands off a paused conversation that was put back on the team bot without returning it to the agent' do
      human_reply
      Conversations::AssignmentService.new(
        conversation: conversation.reload, assignee_id: team.reload.agent_bot_id, assignee_type: 'AgentBot'
      ).perform
      expect(conversation.reload).to have_attributes(status: 'pending', assignee_agent_bot_id: team.agent_bot_id)

      deliver_message(message_type: :incoming)

      expect_handed_off
    end
  end

  describe 'failures in the agent path' do
    let(:async_dispatcher) { Rails.configuration.dispatcher.async_dispatcher }
    let(:core_listeners) { async_dispatcher.listeners - [described_class.instance] }

    before { allow(ChatwootExceptionTracker).to receive(:new).and_call_original }

    # The listener runs inside the core EventDispatcherJob, after the core listeners: an error
    # leaving it would make Sidekiq retry the job and run every core listener again.
    it 'reports the error without failing the event dispatcher job nor running the core listeners twice' do
      message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming)
      clear_enqueued_jobs
      allow(AutomatoAgents::TurnScheduler).to receive(:schedule).and_raise(ActiveRecord::StatementInvalid, 'boom')
      message_listeners = core_listeners.select { |listener| listener.respond_to?(:message_created) }
      message_listeners.each { |listener| allow(listener).to receive(:message_created).and_call_original }

      expect do
        EventDispatcherJob.perform_now(Events::Types::MESSAGE_CREATED, Time.zone.now, message: message)
      end.not_to raise_error

      expect(message_listeners).not_to be_empty
      expect(message_listeners).to all(have_received(:message_created).once)
      expect(ChatwootExceptionTracker).to have_received(:new).with(an_instance_of(ActiveRecord::StatementInvalid), account: account)
    end

    it 'reports an error of the resolution handler without failing the event dispatcher job' do
      allow(AutomatoAgents::ConversationState).to receive(:find_by).and_raise(ActiveRecord::StatementInvalid, 'boom')

      expect do
        EventDispatcherJob.perform_now(Events::Types::CONVERSATION_RESOLVED, Time.zone.now, conversation: conversation)
      end.not_to raise_error

      expect(ChatwootExceptionTracker).to have_received(:new).with(an_instance_of(ActiveRecord::StatementInvalid), account: account)
    end

    it 'hands to humans a conversation taken by the team bot whose turn could not be scheduled' do
      conversation.bot_handoff!
      conversation.resolved!
      allow(AutomatoAgents::TurnScheduler).to receive(:schedule).and_raise(Redis::CannotConnectError)

      deliver_message(message_type: :incoming)

      expect_handed_off
      expect(ChatwootExceptionTracker).to have_received(:new).with(an_instance_of(Redis::CannotConnectError), account: anything)
    end

    it 'hands to humans a conversation paused by a human reply whose handoff failed' do
      human = create(:user, account: account)
      allow(AutomatoAgents::Conversations::PauseService).to receive(:new).and_wrap_original do |original, **arguments|
        allow(arguments[:conversation]).to receive(:bot_handoff!).and_raise(ActiveRecord::Deadlocked)
        original.call(**arguments)
      end

      deliver_message(message_type: :outgoing, sender: human, content: 'Oi, aqui é a Ana')

      expect(AutomatoAgents::ConversationState.find_by(conversation_id: conversation.id)).to be_paused
      expect(conversation.reload).to have_attributes(status: 'open', assignee_agent_bot_id: nil, ai_assignee: nil)
      expect_no_turn_scheduled
    end

    it 'never raises, even when handing back to humans and loading the account fail too' do
      message = Message.find(create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming).id)
      allow(AutomatoAgents::TurnScheduler).to receive(:schedule).and_raise(Redis::CannotConnectError)
      allow(Conversation).to receive(:find_by).and_raise(ActiveRecord::ConnectionNotEstablished)
      allow(Account).to receive(:find).and_raise(ActiveRecord::ConnectionNotEstablished)
      allow(Account).to receive(:find_by).and_raise(ActiveRecord::ConnectionNotEstablished)

      expect do
        described_class.instance.message_created(Events::Base.new(Events::Types::MESSAGE_CREATED, Time.zone.now, message: message))
      end.not_to raise_error

      expect(ChatwootExceptionTracker).to have_received(:new).with(an_instance_of(ActiveRecord::ConnectionNotEstablished), account: nil)
    end

    it 'does not swallow interrupts' do
      message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming)
      allow(AutomatoAgents::TurnScheduler).to receive(:schedule).and_raise(Interrupt)

      expect do
        described_class.instance.message_created(Events::Base.new(Events::Types::MESSAGE_CREATED, Time.zone.now, message: message))
      end.to raise_error(Interrupt)
    end
  end

  describe 'inboxes outside any team' do
    let(:other_inbox) { create(:inbox, account: account) }
    let(:other_conversation) { create(:conversation, account: account, inbox: other_inbox) }
    let(:human) { create(:user, account: account) }

    def sql_queries_of(&)
      queries = []
      callback = lambda do |_name, _started, _finished, _id, payload|
        queries << payload[:sql] unless payload[:name] == 'SCHEMA' || payload[:cached]
      end
      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &)
      queries
    end

    # loaded the way EventDispatcherJob deserializes it: no association loaded
    def event_for_message(sender:, **attributes)
      message = build(:message, account: account, inbox: other_inbox, conversation: other_conversation, **attributes)
      message.sender = sender
      message.save!
      Events::Base.new(Events::Types::MESSAGE_CREATED, Time.zone.now, message: Message.find(message.id))
    end

    it 'makes no query for outgoing messages not written by a person' do
      bot_reply = event_for_message(message_type: :outgoing, sender: create(:agent_bot, account: account))
      template = event_for_message(message_type: :outgoing, sender: nil)

      expect(sql_queries_of { described_class.instance.message_created(bot_reply) }).to be_empty
      expect(sql_queries_of { described_class.instance.message_created(template) }).to be_empty
    end

    it 'only looks the inbox team up for a human reply' do
      reply = event_for_message(message_type: :outgoing, sender: human)

      queries = sql_queries_of { described_class.instance.message_created(reply) }

      expect(queries.size).to eq(1)
      expect(queries.first).to include('automato_agents_teams')
      expect(AutomatoAgents::ConversationState.count).to eq(0)
    end
  end
end
