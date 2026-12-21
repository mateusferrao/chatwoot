# What the agent answer of a turn (AutomatoAgents::Agents::Reply) does by the handoff rules of its
# version: hand the conversation to people by the rule it marked, or send its text, counting an
# unknown answer that does not hand off yet (the unknown_answer rule hands off only on the
# `after`-th one). Shared by the conversation handoff (AutomatoAgents::Handoff), which acts on the
# Chatwoot conversation, and the playground turn, which only simulates it.
class AutomatoAgents::HandoffDecision
  # output: the agent answer parsed from JSON (Agents::Reply).
  def initialize(output, rules)
    @rules = rules
    @reply = AutomatoAgents::Agents::Reply.parse!(output, rules)
  end

  # The rule that hands the conversation off now, nil when the agent text goes to the customer.
  # The block gives the unknown answers counted so far; it is only called for an unknown answer.
  def due_rule
    rule = @reply.rule
    return if rule.nil?
    return rule unless rule == 'unknown_answer'

    rule if yield + 1 >= @rules.after
  end

  # The agent text as the customer gets it on WhatsApp (Chatwoot::ReplyText), which may be several
  # messages.
  def messages
    raise AutomatoAgents::Turn::BlankTextError, 'the agent returned no text' if @reply.text.blank?

    AutomatoAgents::Chatwoot::ReplyText.new(@reply.text).messages
  end

  # The agent did not know the answer: one more for the unknown_answer rule, when it does not hand off.
  def unknown_answer?
    @reply.rule == 'unknown_answer'
  end
end
