# Hands a conversation to people by the handoff rule the agent chose in a turn
# (AutomatoAgents::Agents::Reply). The customer gets the rule message (or the outside_hours one
# while the inbox is out of office), the conversation leaves the bot the native way
# (Conversation#bot_handoff!) and goes to the rule destination: a team or an agent of the
# account, or the general queue. The unknown_answer rule hands off only on the `after`-th unknown
# answer since the conversation came to the agent; the earlier ones are counted in its
# ConversationState, which starts over when the conversation leaves the bot, comes back to the
# agent or is resolved. A form procedure completed in the turn hands off the same way, with its
# own message and destination, recorded under Procedure::HANDOFF_RULE (#deliver_procedure).
class AutomatoAgents::Handoff
  def initialize(run:, rules:)
    @run = run
    @rules = rules
    @conversation = run.conversation
  end

  # output: the agent answer parsed from JSON (Agents::Reply). Yields each message for the customer
  # (the agent text as Chatwoot::ReplyText sends it, which may be several),
  # which the caller sends and records: the agent text, or the rule message when the reply hands
  # the conversation off. A handoff that is not due yet (an unknown answer before the `after`-th)
  # sends the agent text and is counted (AutomatoAgents::HandoffDecision). Returns the rule of the
  # handoff, nil when the agent text was sent.
  def deliver(output, &)
    decision = AutomatoAgents::HandoffDecision.new(output, @rules)
    rule = decision.due_rule { state.unknown_answers_count }
    if rule
      hand_off(rule, @rules.message(rule), @rules.destination(rule), &)
      return rule
    end

    decision.messages.each(&)
    state.update!(unknown_answers_count: state.unknown_answers_count + 1) if decision.unknown_answer?
    nil
  end

  # The procedure (AutomatoAgents::Procedure) completed in the turn: yields its handoff message (or
  # the outside_hours one), which the caller sends and records, in place of an answer of the model.
  def deliver_procedure(procedure, &)
    hand_off(AutomatoAgents::Procedure::HANDOFF_RULE, procedure.handoff_message, procedure.handoff_destination, &)
  end

  private

  # As in the turn failure path, the message goes first because a bot message clears
  # waiting_since; the handoff sets it again even when sending fails. The destination is applied
  # once the conversation left the bot, so assigning an agent does not open it before the handoff
  # event. A person who took the conversation in the meantime (it is no longer pending on the
  # bot) keeps it: no destination, and the step records the skipped handoff.
  def hand_off(rule, rule_message, destination)
    outside_hours = outside_hours?
    message = outside_hours ? @rules.message('outside_hours') : rule_message
    begin
      yield message
    ensure
      handed_off = leave_bot
    end
    return record_handoff(rule, message, outside_hours, skipped: 'taken_by_human') unless handed_off

    applied = apply_destination(destination)
    state.update!(unknown_answers_count: 0)
    record_handoff(rule, message, outside_hours, destination: destination, destination_applied: applied)
  end

  # Conversation#bot_handoff! does nothing on a conversation that is no longer pending.
  def leave_bot
    @conversation.reload
    return false unless @conversation.pending?

    @conversation.bot_handoff!
    true
  end

  def record_handoff(rule, message, outside_hours, **details)
    @run.add_step!(kind: 'handoff', name: rule, output: { rule: rule, outside_hours: outside_hours, message: message, **details })
  end

  def state
    @state ||= AutomatoAgents::ConversationState.for(@conversation)
  end

  # Without working hours set on the inbox, it is never out of office.
  def outside_hours?
    @rules.enabled?('outside_hours') && @conversation.inbox.out_of_office?
  end

  # Returns whether the destination was applied; nil for none. It goes through the core actions
  # of automations and macros (ActionService), which only assign a team of the account, or a
  # confirmed agent of the inbox (or an administrator): a team removed, or an agent who left the
  # inbox, since the version was saved leaves the conversation in the general queue.
  def apply_destination(destination)
    case destination['type']
    when 'team' then ActionService.new(@conversation).assign_team([destination['id']]).present?
    when 'agent' then ActionService.new(@conversation).assign_agent([destination['id']]).present?
    end
  end
end
