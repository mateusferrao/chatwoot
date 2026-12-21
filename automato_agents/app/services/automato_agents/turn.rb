# One agent turn of a conversation served by a team (TurnJob checks that and holds the
# conversation lock): answers the customer messages not answered yet with the team agent, given
# the conversation history and summary (AutomatoAgents::TurnContext), and records the trace (Run
# and Steps) and the LLM usage. Attachments (audio, image, PDF, text files, location) are turned
# into text first by the media port (AutomatoAgents::Media::TurnInput), within per-turn limits;
# the customer's own words in them are what the team knowledge base is searched with.
# The agent answers with its message and whether the conversation goes to a person
# (AutomatoAgents::Agents::Reply), by the handoff rules of the version (AutomatoAgents::Handoff).
# The account monthly budget is checked before calling the AI. On
# any failure the customer gets the account fallback message and the conversation goes to
# humans, so it never stays pending on the bot.
class AutomatoAgents::Turn
  # The agent has no tools, so one provider request answers it (see the time budget in
  # AutomatoAgents::Llm::OpenRouterProvider).
  MAX_TURNS = 1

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

  def human_replies
    AutomatoAgents::Chatwoot::HumanReply.of(@conversation.messages)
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
    agent = turn_context.agent(search_text: input.words, use_cheaper_model: use_cheaper_model)
    llm_calls = []
    agent_started_at = Time.current
    result = run_agent(llm_context, agent, input.text, turn_context.history_entries, llm_calls)
    record_llm_calls(input.text, llm_calls, agent_started_at)
    raise result.error if result.error
    raise BlankTextError, 'the agent returned no text' if result.output.blank?

    ensure_still_served!
    # the agent text, or the message of the handoff it chose
    turn_context.handoff.deliver(result.output) { |text| record_reply(send_text(text)) }
    finish_run('succeeded')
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

  # The callback only collects in memory: ai-agents swallows callback exceptions, so the usage
  # is persisted afterwards, where a failure reaches the fallback path.
  def run_agent(llm_context, agent, input, history_entries, llm_calls)
    collect_llm_call = proc do |_agent_name, called_model, response|
      llm_calls << { model: called_model, response: response, finished_at: Time.current }
    end

    AutomatoAgents::Llm::ContextRunner.new(llm_context).run(
      agent, input,
      context: { conversation_history: history_entries },
      registry: { agent.name => agent },
      max_turns: MAX_TURNS,
      callbacks: { llm_call_complete: [collect_llm_call] }
    )
  end

  def record_llm_calls(input, llm_calls, started_at)
    previous_finish = started_at
    llm_calls.each do |call|
      record_llm_call(input, call, previous_finish)
      previous_finish = call[:finished_at]
    end
  end

  def record_llm_call(input, call, previous_finish)
    response = call[:response]
    entry = AutomatoAgents::Usage::Recorder.record!(
      account: @account, model: call[:model], message: response, team: @team, conversation: @conversation, run: @run
    )
    @run.add_step!(
      kind: 'llm_call',
      name: call[:model],
      input: { text: input },
      output: { content: response.content, input_tokens: entry.input_tokens, output_tokens: entry.output_tokens },
      cost_usd: entry.cost_usd,
      duration_ms: ((call[:finished_at] - previous_finish) * 1000).round
    )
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

  # Team#serves? sees a human reply once its event paused the agent. Until that event is
  # processed, a human reply after the last customer message of the run already means a person
  # is answering (that event then hands the conversation off).
  def still_served?
    @conversation.reload
    @team.reload.serves?(@conversation) && !human_replies.exists?(id: (@run.trigger_message_id + 1)..)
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
