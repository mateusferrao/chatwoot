# Stops a run between its model rounds (AutomatoAgents::Agents::Execution). Llm::ContextRunner
# calls it from the hooks of the chat: before each tool call, whatever the name the model used (an
# unknown one too, which RubyLLM answers without any tool), and before each request. Raising
# there ends the run with that error, before the tool acts or the request is sent:
# - once Execution::TOOL_ROUNDS_DEADLINE has passed since the run started, no tool call runs and
#   no request after the first starts (ToolRoundsDeadlineError), except the final answer of the run
#   (#final_answer!, once the tool rounds are over), which may start until
#   Execution::FINAL_ANSWER_DEADLINE; so a turn with tools stays within the conversation lock (see
#   the time budget in Llm::OpenRouterProvider);
# - once a model call of the run failed to be recorded (Execution), that error is raised: nothing
#   more acts or spends outside the ledger;
# - once every required field of the form procedure of the turn is done (procedure: its
#   Procedures::Progress, completing), no request after the calls of that response starts
#   (ProcedureCompletedSignal): the code completes the turn, without an answer of the model;
# - once the model is in a loop (NoProgressSignal), no other tool round starts and the run goes to
#   the final answer, so a model that repeats calls does not use up the rounds. A response does
#   nothing new when none of its calls has a Tools::Base::EFFECT_STATUSES status (e.g. a note
#   written again, a value already there, a field the customer was not asked recorded as not
#   informed, a tool that does not exist). The loop is two such responses in a row, or one that
#   repeats a call (the same tool and normalized arguments) that already did nothing in the turn,
#   or a refusal of a procedure field already refused in it. One response that does nothing new
#   (e.g. a label already on the conversation) is followed by another round, where the model may do
#   something new.
#
# A tool name the model calls that the agent does not have (Gemini sometimes prefixes it) runs
# nothing, and RubyLLM answers it with an error; the guard records it as a tool_call step with
# status unknown_tool, so the trace shows it and it counts as a call that did nothing.
class AutomatoAgents::Agents::RoundGuard
  # The first failure to record a model call of the run, nil while there is none.
  attr_reader :recording_error

  def initialize(run, procedure: nil)
    @run = run
    @procedure = procedure
    @requests = 0
    # Whether the last response did nothing new, and the calls of the turn that did nothing.
    @idle_response = false
    @idle_calls = Set.new
    @deadline = AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE
  end

  # The next request is the final answer, with no tool call allowed: it may start until the later
  # deadline of the final answer.
  def final_answer!
    @final_answer = true
    @deadline = AutomatoAgents::Agents::Execution::FINAL_ANSWER_DEADLINE
  end

  def recording_failed!(error)
    @recording_error = error if @recording_error.nil?
  end

  # unknown_call: the RubyLLM::ToolCall of a tool the agent does not have, nil for one it has.
  def before_tool_call!(unknown_call = nil)
    check!
    return if unknown_call.nil?

    @run.add_step!(kind: 'tool_call', name: unknown_call.name, input: unknown_call.arguments.to_h, output: { status: 'unknown_tool' })
  end

  # The first request of the run is always sent: the deadline only bounds the tool rounds.
  def before_request!
    @requests += 1
    if @procedure&.completing? && @recording_error.nil?
      raise AutomatoAgents::Agents::ProcedureCompletedSignal, 'the procedure is complete: the code completes the turn'
    end

    return if @requests == 1

    check!
    return if @final_answer

    raise AutomatoAgents::Agents::NoProgressSignal, 'the model repeats tool calls that do nothing new' if in_a_loop?
  end

  private

  def in_a_loop?
    calls = last_response_calls
    return false if calls.empty?

    idle_calls = calls.reject { |call| effect?(call) }
    idle = idle_calls.size == calls.size
    in_loop = idle && (@idle_response || idle_calls.any? { |call| repeat?(call) })
    @idle_response = idle
    @idle_calls.merge(idle_calls.map { |call| call_key(call) })
    in_loop
  end

  # A refusal of a procedure field already refused in the turn, or a call that did nothing before.
  def repeat?(call)
    call['repeated'] == true || @idle_calls.include?(call_key(call))
  end

  # The tool_call steps after the llm_call step of the last response are its calls: name, input
  # and the output fields.
  def last_response_calls
    steps = @run.steps
    last_response = steps.where(kind: 'llm_call').maximum(:position)
    return [] if last_response.nil?

    steps.where(kind: 'tool_call').where(AutomatoAgents::Step.arel_table[:position].gt(last_response))
         .pluck(:name, :input, :output).map { |name, input, output| output.to_h.merge('name' => name, 'input' => input) }
  end

  def effect?(call)
    AutomatoAgents::Tools::Base::EFFECT_STATUSES.include?(call['status']) && call['repeated'] != true
  end

  # The tool and its arguments, as the tool normalizes them (raw for a tool it does not have).
  def call_key(call)
    key = AutomatoAgents::Tools::Registry.key_of(call['name'])
    input = key ? AutomatoAgents::Tools::Registry.tool(key).normalized_arguments(call['input']) : call['input']
    [call['name'], input]
  end

  def check!
    raise @recording_error if @recording_error

    elapsed = Time.current - @run.started_at
    return if elapsed < @deadline

    raise AutomatoAgents::Agents::ToolRoundsDeadlineError, "no more model rounds after #{elapsed.round} s of the turn"
  end
end
