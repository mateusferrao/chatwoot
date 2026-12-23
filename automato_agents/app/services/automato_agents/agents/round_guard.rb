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
#   (ProcedureCompletedSignal): the code completes the turn, without an answer of the model.
class AutomatoAgents::Agents::RoundGuard
  # The first failure to record a model call of the run, nil while there is none.
  attr_reader :recording_error

  def initialize(run, procedure: nil)
    @run = run
    @procedure = procedure
    @requests = 0
    @deadline = AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE
  end

  # The next request is the final answer, with no tool call allowed: it may start until the later
  # deadline of the final answer.
  def final_answer!
    @deadline = AutomatoAgents::Agents::Execution::FINAL_ANSWER_DEADLINE
  end

  def recording_failed!(error)
    @recording_error = error if @recording_error.nil?
  end

  def before_tool_call!
    check!
  end

  # The first request of the run is always sent: the deadline only bounds the tool rounds.
  def before_request!
    @requests += 1
    if @procedure&.completing? && @recording_error.nil?
      raise AutomatoAgents::Agents::ProcedureCompletedSignal, 'the procedure is complete: the code completes the turn'
    end

    check! if @requests > 1
  end

  private

  def check!
    raise @recording_error if @recording_error

    elapsed = Time.current - @run.started_at
    return if elapsed < @deadline

    raise AutomatoAgents::Agents::ToolRoundsDeadlineError, "no more model rounds after #{elapsed.round} s of the turn"
  end
end
