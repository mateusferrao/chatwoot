# Runs the agent of a turn and records each model call as it completes: the usage in the ledger,
# with the team, the conversation (none in the playground) and the run, and an llm_call step.
# Shared by the conversation turn (AutomatoAgents::Turn) and the playground turn
# (AutomatoAgents::Playground::Turn).
#
# An agent without tools answers in one provider request. With tools (AutomatoAgents::Tools), each
# response that calls tools is followed by another request with their results, up to
# MAX_TOOL_ROUNDS (enough for a model that calls the five actions one per response), while
# TOOL_ROUNDS_DEADLINE has not passed. The RoundGuard stops the run before any tool call or later
# request once that deadline has passed, or once a call failed to be recorded. A model that used up
# the rounds, or the time for them, or whose calls of a response all did nothing new (a repeated
# call, Agents::NoProgressSignal), gets one final request where no tool may be called
# (ContextRunner#final_answer; a tool call of its last response stopped by the deadline gets a
# result saying so), recorded after a tool_rounds_limit step, so the actions never make the turn
# fail; that request only starts before FINAL_ANSWER_DEADLINE, otherwise the run fails as before.
# An answer that tells the customer the conversation went to a person while its handoff is
# "nenhuma" (Agents::HandoffClaim) gets one more request like that, asking to agree the two, also
# only before FINAL_ANSWER_DEADLINE (#coherent_handoff).
# These bounds keep the turn within the conversation lock (see the time budget in
# AutomatoAgents::Llm::OpenRouterProvider). The tool calls record their own tool_call steps,
# between the llm_call steps.
#
# With an open form procedure (procedure: its Procedures::Progress), the fields the agent records
# count in the same rounds (a customer who gives several fields in one message fits even when the
# model records them one per response). Once every required field is done, the other calls of
# that response still run, and the run ends before the next request (Agents::ProcedureCompletedSignal),
# and also when that was the last round or the deadline passed: the code completes the turn, with
# no answer of the model (no final answer either).
class AutomatoAgents::Agents::Execution
  # The requests after the first that a turn with tools may make before the final answer.
  MAX_TOOL_ROUNDS = 5
  # Seconds since the run started after which no tool call runs and no request after the first
  # starts, but the final answer.
  TOOL_ROUNDS_DEADLINE = 170
  # Seconds since the run started after which the final answer does not start either: it ends by
  # 200 + 85 = 285 s, within the conversation lock of 300 s (Llm::OpenRouterProvider).
  FINAL_ANSWER_DEADLINE = 200
  # The errors that end the tool rounds, followed by the final answer while there is time.
  FINAL_ANSWER_CAUSES = {
    ::Agents::Runner::MaxTurnsExceeded => 'max_tool_rounds', AutomatoAgents::Agents::ToolRoundsDeadlineError => 'deadline',
    AutomatoAgents::Agents::NoProgressSignal => 'no_progress'
  }.freeze
  # The errors that end the run once every required field of the procedure is done, not a failure then.
  PROCEDURE_STOPS = [
    AutomatoAgents::Agents::ProcedureCompletedSignal, ::Agents::Runner::MaxTurnsExceeded, AutomatoAgents::Agents::ToolRoundsDeadlineError
  ].freeze

  # procedure: the open Procedures::Progress of the turn, nil without one.
  def initialize(run:, llm_context:, procedure: nil)
    @run = run
    @llm_context = llm_context
    @procedure = procedure
  end

  # input: the text of the customer messages the turn answers; history_entries: the
  # conversation_history before them. Returns the agent output (the JSON of Agents::Reply), once
  # its calls are recorded, or nil once every required field of the procedure is done (the caller
  # completes it); raises the error of the run, or Turn::BlankTextError without output.
  def output(agent, input, history_entries)
    @guard = AutomatoAgents::Agents::RoundGuard.new(@run, procedure: @procedure)
    @runner = AutomatoAgents::Llm::ContextRunner.new(@llm_context, guard: @guard)
    result = run_agent(agent, input, history_entries)
    raise @guard.recording_error if @guard.recording_error
    return if procedure_completing?(result.error)

    output = result.error ? final_answer(result.error, agent, input) : result.output
    output = coherent_handoff(output, agent, input) if AutomatoAgents::Agents::HandoffClaim.claimed?(output)
    raise AutomatoAgents::Turn::BlankTextError, 'the agent returned no text' if output.blank?

    output
  end

  private

  # The tool rounds, or the time for them, ran out, or a round did nothing new: one more request
  # where no tool may be called, while FINAL_ANSWER_DEADLINE allows it. Any other error, or no time
  # left, fails the run as before.
  def final_answer(error, agent, input)
    reason = FINAL_ANSWER_CAUSES.find { |cause, _reason| error.is_a?(cause) }&.last
    raise error unless reason && Time.current - @run.started_at < FINAL_ANSWER_DEADLINE

    @run.add_step!(kind: 'tool_rounds_limit', name: 'final_answer', output: { reason: reason, max_tool_rounds: MAX_TOOL_ROUNDS })
    request_without_tools(agent, input) { @runner.final_answer }
  end

  # The answer tells the customer the conversation went to a person, with no handoff: one more
  # request, with no tool call allowed, asks the model to agree the two (HandoffClaim::CORRECTION),
  # while FINAL_ANSWER_DEADLINE allows it. A second answer that still disagrees is kept, as is the
  # first one when there is no time left, with a guardrail step telling so.
  def coherent_handoff(output, agent, input)
    if Time.current - @run.started_at >= FINAL_ANSWER_DEADLINE
      @run.add_step!(kind: 'guardrail', name: 'handoff_claim_no_time', output: { resposta: output['resposta'] })
      return output
    end

    @run.add_step!(kind: 'guardrail', name: 'handoff_claim', output: { resposta: output['resposta'] })
    corrected = request_without_tools(agent, input) { @runner.follow_up(AutomatoAgents::Agents::HandoffClaim::CORRECTION) }
    return corrected unless AutomatoAgents::Agents::HandoffClaim.claimed?(corrected)

    @run.add_step!(kind: 'guardrail', name: 'handoff_claim_kept', output: { resposta: corrected['resposta'] })
    corrected
  end

  # One more request on the chat of the run, made by the block, with no tool call allowed; its
  # llm_call is recorded. Returns the answer parsed from JSON.
  def request_without_tools(agent, input)
    @guard.final_answer!
    started_at = Time.current
    response = yield
    record_llm_call(input, agent.model, response, started_at)
    raise @guard.recording_error if @guard.recording_error

    response.parsed
  end

  def run_agent(agent, input, history_entries)
    request_started_at = Time.current
    start_request = proc { request_started_at = Time.current }
    record_call = proc do |_agent_name, called_model, response|
      record_llm_call(input, called_model, response, request_started_at)
    end

    @runner.run(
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

  def procedure_completing?(error)
    @procedure&.completing? && (error.nil? || PROCEDURE_STOPS.any? { |stop| error.is_a?(stop) })
  end

  # Called by ai-agents right after each response (agent_thinking right before each request).
  # ai-agents swallows callback exceptions, so a failure goes to the guard, which stops any tool
  # call or request after it, and #output raises it, where it reaches the fallback path.
  def record_llm_call(input, called_model, response, request_started_at)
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
    @guard.recording_failed!(e)
  end
end
