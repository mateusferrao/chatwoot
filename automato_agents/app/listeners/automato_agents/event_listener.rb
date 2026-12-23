# Runs inside the core EventDispatcherJob, after the core listeners (AsyncDispatcherExtension).
# Its errors are reported and never leave the handlers: Sidekiq would retry the job and every core
# listener would run again (notifications, webhooks, reporting events), in every account. Without
# that retry, a conversation left half routed on the team bot goes to humans instead.
class AutomatoAgents::EventListener < BaseListener
  def message_created(event)
    message = event.data[:message]
    return if message.private?

    if message.incoming?
      route_incoming(message.conversation)
    elsif human_reply_candidate?(message)
      pause_agent(message)
    end
  rescue StandardError => e
    report_failure(e, message)
    hand_back_to_humans(message)
  end

  # Resolving ends the pause, so the agent answers the conversation when it is reopened, and
  # starts the count of unknown answers (the unknown_answer handoff rule) and the form procedure over.
  def conversation_resolved(event)
    conversation = event.data[:conversation]

    AutomatoAgents::ConversationState.find_by(conversation_id: conversation.id)&.start_over!
  rescue StandardError => e
    report_failure(e, conversation)
  end

  private

  # No I/O here, so reporting cannot fail too: the account goes to the tracker only when loaded.
  def report_failure(error, record)
    Rails.logger.error("[AutomatoAgents] event listener failed for account=#{record.account_id}: #{error.class}")
    ChatwootExceptionTracker.new(error, account: record.association(:account).target).capture_exception
  end

  # Best effort after a failure: a conversation still pending on a team bot (e.g. assigned but its
  # turn not scheduled, or paused but not handed off) would otherwise wait unseen until the
  # customer writes again.
  def hand_back_to_humans(message)
    conversation = Conversation.find_by(id: message.conversation_id)
    conversation.bot_handoff! if conversation&.pending? && automato_bot_assigned?(conversation)
  rescue StandardError => e
    report_failure(e, message)
  end

  def route_incoming(conversation)
    return unless conversation.pending?

    route(conversation, AutomatoAgents::Team.for_inbox_id(conversation.inbox_id))
  end

  # Checked in memory, so the outgoing messages of bots, campaigns and templates cost no query:
  # only a person (an agent, or the business from the native app) can write a human reply.
  def human_reply_candidate?(message)
    message.outgoing? && (message.sender_type == 'User' || message.content_attributes['external_echo'].present?)
  end

  # A human (or the business, from the native app) answered the customer: the agent stops
  # answering this conversation until it is returned to the agent. The exact rule is the one
  # the turn uses (Chatwoot::HumanReply), so pausing and answering never disagree.
  def pause_agent(message)
    return if AutomatoAgents::Team.for_inbox_id(message.inbox_id).nil?
    return unless AutomatoAgents::Chatwoot::HumanReply.of(Message.where(id: message.id)).exists?

    AutomatoAgents::Conversations::PauseService.new(conversation: message.conversation, user: message.sender).perform
  end

  # A pending conversation is either answered by the inbox team, taken by it, or handed off to
  # humans so it does not stay pending with nobody (Chatwoot reopens resolved conversations of
  # bot inboxes as pending).
  def route(conversation, team)
    return route_automato_conversation(conversation, team) if automato_bot_assigned?(conversation)
    return if team.nil?

    if conversation.assignee_id.present?
      conversation.bot_handoff!
    elsif conversation.assignee_agent_bot_id.nil?
      route_unassigned(conversation, team)
    end
  end

  # Assigned to a bot of one of our teams: answer it, or hand it off when the inbox team no
  # longer serves it (team disabled or destroyed, account disabled, inbox moved out, agent
  # paused by a human reply).
  def route_automato_conversation(conversation, team)
    if team&.serves?(conversation)
      schedule_turn(conversation)
    else
      conversation.bot_handoff!
    end
  end

  # Pending without bot nor human: the team takes it, unless the agent is paused there (e.g.
  # reopened before its resolution event was processed), which goes back to humans.
  def route_unassigned(conversation, team)
    if AutomatoAgents::ConversationState.paused?(conversation)
      conversation.bot_handoff!
    elsif team.switched_on?
      take_over(conversation, team)
    end
  end

  def automato_bot_assigned?(conversation)
    return false unless conversation.ai_assignee_type == 'AgentBot'

    agent_bot = conversation.ai_assignee
    agent_bot.present? && agent_bot.bot_config.to_h.key?('automato_agents_team_id')
  end

  # When the team cannot take it (its bot was deleted from the account settings), humans do:
  # the conversation must not stay pending without owner.
  def take_over(conversation, team)
    Conversations::AssignmentService.new(
      conversation: conversation,
      assignee_id: team.agent_bot_id,
      assignee_type: 'AgentBot'
    ).perform

    if team.serves?(conversation)
      schedule_turn(conversation)
    else
      conversation.bot_handoff!
    end
  end

  def schedule_turn(conversation)
    AutomatoAgents::TurnScheduler.schedule(conversation)
  end
end
