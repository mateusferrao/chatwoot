# One agent turn of a conversation served by a team (TurnJob checks that and holds the
# conversation lock): answers the customer messages not answered yet with the team agent, given
# the conversation history and summary (AutomatoAgents::TurnContext), and records the trace (Run
# and Steps) and the LLM usage. Attachments (audio, image, PDF, text files, location) are turned
# into text first by the media port (AutomatoAgents::Media::TurnInput), within per-turn limits;
# the customer's own words in them are what the team knowledge base is searched with.
# The agent answers with its message and whether the conversation goes to a person
# (AutomatoAgents::Agents::Reply), by the handoff rules of the version (AutomatoAgents::Handoff).
# When the fields the agent records complete the form procedure of the version, the code completes
# the turn instead: the procedure actions (Procedures::Completion) and its handoff; a procedure left
# completing by an earlier turn that stopped before is completed so, without the agent.
# The account monthly budget is checked before calling the AI. On
# any failure the customer gets the account fallback message and the conversation goes to
# humans, so it never stays pending on the bot.
class AutomatoAgents::Turn
  class BlankTextError < StandardError
  end

  # A human took over or replied, the conversation was resolved, or the team or account was
  # disabled while the agent was thinking: the agent must stay silent.
  class NoLongerServedError < StandardError
  end

  def initialize(conversation)
    @conversation = conversation
    @account = conversation.account
    @team = AutomatoAgents::Team.for_inbox(conversation.inbox)
    @setting = AutomatoAgents::AccountSetting.for(@account)
  end

  def perform
    messages = unanswered_customer_messages
    # nothing new since the last answer: a repeated turn must not answer twice
    return if messages.empty?

    start_run(messages.last)
    run_turn(messages)
  end

  private

  # Messages that arrive while a turn runs are left for the next turn. They count in the
  # account history limit; older unanswered ones go into the summary.
  def unanswered_customer_messages
    AutomatoAgents::Chatwoot::UnansweredMessages.of(@conversation, @team.agent_bot_id)
                                                .includes(attachments: { file_attachment: :blob })
                                                .reorder(id: :desc).limit(@setting.history_messages_limit).to_a.reverse
  end

  # trigger_message_id is the last customer message this run answers
  def start_run(last_message)
    @run = AutomatoAgents::Run.create!(
      account: @account,
      team: @team,
      conversation: @conversation,
      status: 'running',
      trigger_message_id: last_message.id,
      started_at: Time.current
    )
  end

  # Messages with neither text nor attachments need no AI. Otherwise the budget is checked
  # before the media conversions, as they are AI calls too.
  def run_turn(messages)
    return reply_to_unsupported_input if messages.all? { |message| nothing_to_read?(message) }

    policy = exceeded_budget_policy
    return hand_off_over_budget if policy == 'handoff'

    input = customer_input(messages)
    return reply_to_unsupported_input if input.text.blank?

    answer(messages, input, use_cheaper_model: policy == 'cheaper_model')
  rescue StandardError => e
    fail_run(e)
  ensure
    # an interruption (e.g. Sidekiq shutdown) or a failure while failing must not leave the run running
    mark_interrupted($ERROR_INFO) if @run.status_in_database == 'running'
  end

  # Checked before any AI call. Returns the account budget policy, recorded as a budget step,
  # when the monthly budget is exceeded; nil within the budget.
  def exceeded_budget_policy
    budget = AutomatoAgents::Budget.new(@account)
    return if budget.status == :ok

    policy = @setting.budget_policy
    Rails.logger.warn("[AutomatoAgents] monthly AI budget exceeded account=#{@account.id} run=#{@run.id} policy=#{policy}")
    @run.add_step!(
      kind: 'budget', name: policy,
      output: { policy: policy, spent_brl: budget.spent_brl, monthly_budget_brl: @setting.monthly_budget_brl }
    )
    policy
  end

  # The handoff budget policy: the customer is told and handed to humans without any AI call.
  # The run succeeds, as the policy did what the account asked; the budget step tells it apart.
  def hand_off_over_budget
    ensure_still_served!
    send_budget_message
    finish_run('succeeded')
  end

  # Carries the ReplyMarker like any answer, so a repeated turn does not send it again. As in
  # the failure path, the message goes first because a bot message clears waiting_since; the
  # handoff sets it again even when sending fails.
  def send_budget_message
    record_reply(send_text(@setting.budget_exceeded_message))
  ensure
    @conversation.reload.bot_handoff!
  end

  # Nothing in the messages became text (e.g. only a video, a sticker or an attachment that failed):
  # the customer is asked to write, without calling the agent, which keeps the conversation.
  def reply_to_unsupported_input
    ensure_still_served!
    @run.add_step!(kind: 'unsupported_input', name: 'no_text')
    record_reply(send_text(@setting.unsupported_input_message))
    finish_run('succeeded')
  end

  # input: the Media::TurnInput::Input of the messages.
  def answer(messages, input, use_cheaper_model:)
    # resolved before any request, so a missing key raises here
    llm_context = AutomatoAgents::Llm::OpenRouterProvider.new(account: @account).context
    turn_context = AutomatoAgents::TurnContext.new(run: @run, setting: @setting, llm_context: llm_context, messages: messages)
    output = agent_output(turn_context, llm_context, input, use_cheaper_model) unless turn_context.procedure&.completing?

    ensure_still_served!
    deliver(turn_context, output)
    finish_run('succeeded')
  end

  def agent_output(turn_context, llm_context, input, use_cheaper_model)
    agent = turn_context.agent(input: input, use_cheaper_model: use_cheaper_model)
    execution = AutomatoAgents::Agents::Execution.new(run: @run, llm_context: llm_context, procedure: turn_context.procedure)
    execution.output(agent, input.text, turn_context.history_entries)
  end

  # The agent text, or the message of the handoff it chose, which asked the customer the next field
  # of an open procedure; or, once every required field of the procedure is done, its actions and,
  # while the team still serves the conversation, its handoff message, then it is completed.
  def deliver(turn_context, output)
    procedure = turn_context.procedure
    return complete_procedure(turn_context, procedure) if procedure&.completing?

    rule = turn_context.handoff.deliver(output) { |text| record_reply(send_text(text)) }
    procedure&.next_field_asked! if rule.nil?
  end

  def complete_procedure(turn_context, procedure)
    AutomatoAgents::Procedures::Completion.new(run: @run, progress: procedure).apply!
    ensure_still_served!
    turn_context.handoff.deliver_procedure(procedure.procedure) { |text| record_reply(send_text(text)) }
    procedure.complete!
  end

  def record_reply(reply)
    @reply_sent = true
    @run.add_step!(kind: 'message_sent', name: 'send_text', output: { message_id: reply.id, content: reply.content })
  end

  def nothing_to_read?(message)
    message.content.blank? && message.attachments.empty?
  end

  def customer_input(messages)
    AutomatoAgents::Media::TurnInput.new(run: @run, setting: @setting).read(messages)
  end

  # The run records the error first, so it is kept when sending the fallback fails too. The
  # customer is told and handed to humans only while the team still serves the conversation
  # and has not answered it yet. The fallback goes first because a bot message clears
  # waiting_since; the handoff sets it again even when sending fails.
  def fail_run(error)
    Rails.logger.error("[AutomatoAgents] turn failed run=#{@run.id} conversation=#{@conversation.id}: #{error.class}")
    @run.add_step!(kind: 'error', name: error.class.name, output: { message: error.message })
    finish_run('failed', error)
    hand_off_with_fallback if !@reply_sent && still_served?
  end

  # The fallback answers the customer messages of the run too, so they are not sent to the
  # agent again if the conversation is returned to it.
  def hand_off_with_fallback
    send_text(@setting.fallback_message)
  ensure
    @conversation.reload.bot_handoff!
  end

  def send_text(content)
    AutomatoAgents::Chatwoot::Replier.send_text(
      conversation: @conversation,
      agent_bot: @team.agent_bot,
      content: content,
      content_attributes: AutomatoAgents::Chatwoot::ReplyMarker.content_attributes(run_id: @run.id, answered_through: @run.trigger_message_id)
    )
  end

  def ensure_still_served!
    raise NoLongerServedError, 'the conversation is no longer served by the team' unless still_served?
  end

  # The run shares the conversation and the team of the turn, so they are reloaded here too.
  def still_served?
    @run.still_served?
  end

  def finish_run(status, error = nil)
    @run.update!(
      status: status,
      finished_at: Time.current,
      cost_usd: known_cost,
      error_class: error&.class&.name,
      error_message: error&.message
    )
  end

  # error is nil when the thread was killed without an exception
  def mark_interrupted(error)
    @run.update!(status: 'failed', finished_at: Time.current, error_class: error&.class&.name || 'Interrupted', error_message: error&.message)
  end

  def known_cost
    costs = @run.usage_entries.pluck(:cost_usd).compact
    costs.sum if costs.any?
  end
end
