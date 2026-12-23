# What the agent sees in a turn: the team agent (Agents::Builder) with the knowledge base chunks
# found for the customer text (Knowledge::Search) and the conversation summary in its
# instructions, and the public messages before the ones it answers as history
# (Chatwoot::ConversationHistory), within the account history limit. Bringing the summary up to
# date is an AI call of its own, with the account cheaper model, recorded in the run; so is the
# embedding of the knowledge search. The agent gets the tools on in the same version, acting on
# the conversation (AutomatoAgents::Tools::Registry), with the actions it already did there in
# earlier turns (Agents::Builder). Its answer is delivered by the handoff rules
# of that version (AutomatoAgents::Handoff). With the form procedure of the version still open in
# the conversation (#procedure), the agent records its fields too, and once they complete it the
# code completes the turn (AutomatoAgents::Turn).
class AutomatoAgents::TurnContext
  # messages: the unanswered customer messages the turn answers, oldest first
  def initialize(run:, setting:, llm_context:, messages:)
    @run = run
    @setting = setting
    @llm_context = llm_context
    @messages = messages
  end

  # input: the Media::TurnInput::Input of the messages it answers, whose words and material the
  # knowledge base is searched with.
  def agent(input:, use_cheaper_model:)
    knowledge = AutomatoAgents::Knowledge::Search.new(run: @run, setting: @setting)
                                                 .chunks_for(input.words, material: input.material, previous_text: history.last_customer_words)
    summary = AutomatoAgents::Conversations::Summarizer.new(run: @run, llm_context: @llm_context, model: @setting.cheaper_model)
                                                       .summarize(conversation_state, history)
    agent_tools = tools(customer_text(input))
    builder.build(use_cheaper_model: use_cheaper_model, first_reply: first_reply?, summary: summary, knowledge: knowledge, tools: agent_tools)
  end

  # Delivers the agent answer, by the handoff rules it chose from (Agents::Builder#handoff_rules).
  def handoff
    AutomatoAgents::Handoff.new(run: @run, rules: builder.handoff_rules)
  end

  # The progress of the form procedure of the version in the conversation (ConversationState),
  # nil without a procedure or once it is completed there.
  def procedure
    return @procedure if defined?(@procedure)

    @procedure = AutomatoAgents::Procedures::Progress.open_for(builder.version, conversation_state)
  end

  # The conversation_history of the run, read once per turn.
  def history_entries
    @history_entries ||= history.entries
  end

  private

  def builder
    @builder ||= AutomatoAgents::Agents::Builder.for(run: @run, setting: @setting)
  end

  def tools(customer_text)
    AutomatoAgents::Tools::Registry.for(builder.version, run: @run, simulated: false, customer_text: customer_text, procedure: procedure)
  end

  # What the customer wrote: the customer messages of the history (with the text of their media),
  # the ones the turn answers and the latest customer messages of the conversation, read only if a
  # tool checks a value; with the contact name. Not the summary, which the model writes from
  # everyone's messages.
  def customer_text(input)
    customer_entries = history_entries.select { |entry| entry[:role] == :user }.pluck(:content)
    AutomatoAgents::Tools::CustomerText.new(profile_name: @run.conversation.contact&.name) do
      [*customer_entries, input.text, *history.customer_contents]
    end
  end

  def history
    @history ||= AutomatoAgents::Chatwoot::ConversationHistory.new(
      @run.conversation,
      answering_ids: @messages.map(&:id),
      limit: @setting.history_messages_limit - @messages.size,
      summarized_through: conversation_state.summarized_through_message_id
    )
  end

  def conversation_state
    @conversation_state ||= AutomatoAgents::ConversationState.for(@run.conversation)
  end

  # The greeting guide only applies before the team bot first answers the conversation (its
  # private notes are not answers).
  def first_reply?
    !@run.conversation.messages.outgoing.exists?(private: false, sender_type: 'AgentBot', sender_id: @run.team.agent_bot_id)
  end
end
