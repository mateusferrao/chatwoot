# Runs the agent of a turn and records each model call as it completes: the usage in the ledger,
# with the team, the conversation (none in the playground) and the run, and an llm_call step.
# Shared by the conversation turn (AutomatoAgents::Turn) and the playground turn
# (AutomatoAgents::Playground::Turn).
#
# An agent without tools answers in one provider request. With tools (AutomatoAgents::Tools), each
# response that calls tools is followed by another request with their results, up to
# MAX_TOOL_ROUNDS; a model that keeps calling tools fails the run (Agents::Runner::MaxTurnsExceeded),
# and so does a tool call after TOOL_ROUNDS_DEADLINE (AutomatoAgents::Tools::Base). Both keep the
# turn within the conversation lock (see the time budget in AutomatoAgents::Llm::OpenRouterProvider).
# The tool calls record their own tool_call steps, between the llm_call steps.
class AutomatoAgents::Agents::Execution
  # The requests after the first that a turn with tools may make.
  MAX_TOOL_ROUNDS = 2
  # Seconds since the turn started after which no tool call runs, so no request after one starts.
  TOOL_ROUNDS_DEADLINE = 170

  def initialize(run:, llm_context:)
    @run = run
    @llm_context = llm_context
  end

  # input: the text of the customer messages the turn answers; history_entries: the
  # conversation_history before them. Returns the agent output (the JSON of Agents::Reply), once
  # its calls are recorded; raises the error of the run, or Turn::BlankTextError without output.
  def output(agent, input, history_entries)
    result = run_agent(agent, input, history_entries)
    raise @recording_error if @recording_error
    raise result.error if result.error
    raise AutomatoAgents::Turn::BlankTextError, 'the agent returned no text' if result.output.blank?

    result.output
  end

  private

  def run_agent(agent, input, history_entries)
    request_started_at = Time.current
    start_request = proc { request_started_at = Time.current }
    record_call = proc do |_agent_name, called_model, response|
      record_llm_call(input, called_model, response, request_started_at)
    end

    AutomatoAgents::Llm::ContextRunner.new(@llm_context).run(
      agent, input,
      context: { conversation_history: history_entries },
      registry: { agent.name => agent },
      max_turns: max_turns(agent),
      callbacks: { agent_thinking: [start_request], llm_call_complete: [record_call] }
    )
  end

  def max_turns(agent)
    agent.tools.empty? ? 1 : 1 + MAX_TOOL_ROUNDS
  end

  # Called by ai-agents right after each response (agent_thinking right before each request).
  # ai-agents swallows callback exceptions, so the first failure is kept for #output to raise,
  # where it reaches the fallback path.
  def record_llm_call(input, called_model, response, request_started_at)
    return if @recording_error

    entry = AutomatoAgents::Usage::Recorder.record!(
      account: @run.account, model: called_model, message: response, team: @run.team, conversation: @run.conversation, run: @run
    )
    @run.add_step!(
      kind: 'llm_call',
      name: called_model,
      input: { text: input },
      output: { content: response.content, input_tokens: entry.input_tokens, output_tokens: entry.output_tokens },
      cost_usd: entry.cost_usd,
      duration_ms: ((Time.current - request_started_at) * 1000).round
    )
  rescue StandardError => e
    @recording_error = e
  end
end
