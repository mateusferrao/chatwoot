# Stops a run between its model rounds (AutomatoAgents::Agents::Execution). Llm::ContextRunner
# calls it from the hooks of the chat: before each tool call, whatever the name the model used (an
# unknown one too, which RubyLLM answers without any tool), and before each request. Raising
# there ends the run with that error, before the tool acts or the request is sent:
# - once Execution::TOOL_ROUNDS_DEADLINE has passed since the run started, no tool call runs and
#   no request after the first starts (ToolRoundsDeadlineError), so a turn with tools stays
#   within the conversation lock (see the time budget in Llm::OpenRouterProvider);
# - once a model call of the run failed to be recorded (Execution), that error is raised: nothing
#   more acts or spends outside the ledger.
class AutomatoAgents::Agents::RoundGuard
  # The first failure to record a model call of the run, nil while there is none.
  attr_reader :recording_error

  def initialize(run)
    @run = run
    @requests = 0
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
    check! if @requests > 1
  end

  private

  def check!
    raise @recording_error if @recording_error

    elapsed = Time.current - @run.started_at
    return if elapsed < AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE

    raise AutomatoAgents::Agents::ToolRoundsDeadlineError, "no tool round after #{elapsed.round} s of the turn"
  end
end
