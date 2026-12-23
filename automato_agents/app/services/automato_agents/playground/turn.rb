# One agent turn of a playground session (AutomatoAgents::PlaygroundSession), run by
# AutomatoAgents::Playground::TurnJob under the session lock. It answers the customer messages of
# the session not answered yet as the conversation turn (AutomatoAgents::Turn) does, with the same
# pieces: the media port turns the attachments into text, the team knowledge base is searched, the
# agent of the session version (Agents::Builder) answers (Agents::Execution, usage in the
# ledger with the run) and the handoff rules decide (HandoffDecision). Everything stays in the
# session: the replies are agent messages of it, nothing goes to WhatsApp or to the account CRM.
# Unlike the real turn:
# - the history is the latest session messages within the account limit, with no summary;
# - the contact name is CONTACT_NAME;
# - there is no budget policy (it is a tool of the Automato team), though the cost goes to the ledger;
# - a handoff is simulated: the customer gets the rule message, the step records the rule and its
#   destination, and the session takes no more messages. outside_hours never applies (no inbox);
# - the tools of the version are simulated: each call is checked and recorded as a tool_call step
#   with simulated: true, and nothing is applied (AutomatoAgents::Tools::Base);
# - the form procedure of the version keeps its progress in the session (the test goes on as the
#   conversation would); once its required fields are done, its actions are simulated and so is
#   its handoff;
# - on a failure the session gets the account fallback message, with nothing handed off.
class AutomatoAgents::Playground::Turn
  CONTACT_NAME = 'Cliente de teste'.freeze

  def initialize(session)
    @session = session
    @account = session.account
    @setting = AutomatoAgents::AccountSetting.for(@account)
  end

  def perform
    messages = unanswered_customer_messages
    # nothing new since the last answer: a repeated job must not answer twice
    return if messages.empty?

    start_run(messages.last)
    run_turn(messages)
  end

  private

  def unanswered_customer_messages
    @session.unanswered_customer_messages.includes(attachments: { file_attachment: :blob })
            .reorder(id: :desc).limit(@setting.history_messages_limit).to_a.reverse
  end

  # trigger_message_id is the last session message this run answers
  def start_run(last_message)
    @run = AutomatoAgents::Run.create!(
      account: @account,
      team: @session.team,
      playground_session: @session,
      status: 'running',
      trigger_message_id: last_message.id,
      started_at: Time.current
    )
  end

  def run_turn(messages)
    input = AutomatoAgents::Media::TurnInput.new(run: @run, setting: @setting).read(messages)
    return reply_to_unsupported_input if input.text.blank?

    answer(messages, input)
  rescue StandardError => e
    fail_run(e)
  ensure
    # an interruption (e.g. Sidekiq shutdown) or a failure while failing must not leave the run running
    mark_interrupted($ERROR_INFO) if @run.status_in_database == 'running'
  end

  # Nothing in the messages became text: the customer is asked to write, without calling the agent.
  def reply_to_unsupported_input
    @run.add_step!(kind: 'unsupported_input', name: 'no_text')
    reply(@setting.unsupported_input_message)
    finish_run('succeeded')
  end

  # input: the Media::TurnInput::Input of the messages.
  # A procedure left completing by an earlier turn that stopped before is completed without the agent.
  def answer(messages, input)
    procedure&.completing? ? complete_procedure : answer_with_agent(messages, input)
    finish_run('succeeded')
  end

  def answer_with_agent(messages, input)
    # resolved before any request, so a missing key raises here
    llm_context = AutomatoAgents::Llm::OpenRouterProvider.new(account: @account).context
    history = AutomatoAgents::Playground::History.new(@session, answering: messages, limit: @setting.history_messages_limit - messages.size)
    entries = history.entries
    agent_tools = tools(customer_text(input, entries, history))
    agent = builder.build(use_cheaper_model: false, first_reply: first_reply?, summary: nil, knowledge: knowledge(input, history), tools: agent_tools)
    execution = AutomatoAgents::Agents::Execution.new(run: @run, llm_context: llm_context, procedure: procedure)
    output = execution.output(agent, input.text, entries)
    procedure&.completing? ? complete_procedure : deliver(AutomatoAgents::HandoffDecision.new(output, builder.handoff_rules))
  end

  def knowledge(input, history)
    AutomatoAgents::Knowledge::Search.new(run: @run, setting: @setting)
                                     .chunks_for(input.words, material: input.material, previous_text: history.last_customer_words)
  end

  def tools(customer_text)
    AutomatoAgents::Tools::Registry.for(@session.agent_version, run: @run, simulated: true, customer_text: customer_text, procedure: procedure)
  end

  # What the customer wrote in the session: the history entries, the messages the turn answers and
  # the latest customer messages of the session, read only if a tool checks a value; with the test
  # contact name.
  def customer_text(input, entries, history)
    customer_entries = entries.select { |entry| entry[:role] == :user }.pluck(:content)
    AutomatoAgents::Tools::CustomerText.new(profile_name: CONTACT_NAME) { [*customer_entries, input.text, *history.customer_contents] }
  end

  # The open procedure of the session version, nil without one or once completed in the session.
  def procedure
    return @procedure if defined?(@procedure)

    @procedure = AutomatoAgents::Procedures::Progress.open_for(@session.agent_version, @session)
  end

  # The actions of the procedure whose required fields are done, simulated, and its simulated handoff.
  def complete_procedure
    AutomatoAgents::Procedures::Completion.new(run: @run, progress: procedure).apply!
    simulate_handoff(AutomatoAgents::Procedure::HANDOFF_RULE, procedure.procedure.handoff_message, procedure.procedure.handoff_destination)
    procedure.complete!
  end

  def builder
    @builder ||= AutomatoAgents::Agents::Builder.new(@session.agent_version, @setting, CONTACT_NAME)
  end

  # The greeting guide only applies before the agent first answers the session.
  def first_reply?
    !@session.messages.exists?(role: 'agent')
  end

  def deliver(decision)
    rule = decision.due_rule { @session.unknown_answers_count }
    return simulate_handoff(rule, builder.handoff_rules.message(rule), builder.handoff_rules.destination(rule)) if rule

    decision.messages.each { |text| reply(text) }
    @session.update!(unknown_answers_count: @session.unknown_answers_count + 1) if decision.unknown_answer?
  end

  # The message the customer would get, the step of the real handoff (without applying the
  # destination) and the session closed for new messages.
  def simulate_handoff(rule, message, destination)
    reply(message)
    @session.update!(handed_off_rule: rule, unknown_answers_count: 0)
    @run.add_step!(kind: 'handoff', name: rule, output: { rule: rule, message: message, destination: destination, simulated: true })
  end

  def reply(content)
    message = write(content)
    @replied = true
    @run.add_step!(kind: 'message_sent', name: 'playground', output: { message_id: message.id, content: message.content })
  end

  def write(content)
    @session.messages.create!(role: 'agent', content: content, run: @run)
  end

  # The run records the error first, so it is kept when writing the fallback fails too. The
  # session shows the fallback the customer would get, unless the agent already replied.
  def fail_run(error)
    Rails.logger.error("[AutomatoAgents] playground turn failed run=#{@run.id} session=#{@session.id}: #{error.class}")
    @run.add_step!(kind: 'error', name: error.class.name, output: { message: error.message })
    finish_run('failed', error)
    write(@setting.fallback_message) unless @replied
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
