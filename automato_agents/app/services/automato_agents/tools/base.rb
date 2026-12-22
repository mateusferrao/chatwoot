# A tool the agent of a turn may call (an Agents::Tool of ai-agents, built for the turn by
# AutomatoAgents::Tools::Registry). The model chooses the arguments; the tool checks them in code
# against the configuration of the version (AgentTools) before acting, so a value out of the list
# is never applied. In the playground the tool is simulated: it checks the arguments and records
# what it would do, without acting.
#
# Each call is recorded as a tool_call step of the run: the arguments, the result (with
# simulated: true in the playground) and the duration. An unexpected error is recorded in the step
# and raised, so the turn takes its failure path.
#
# A tool call is followed by another request to the model, with its result. So no call runs once
# Agents::Execution::TOOL_ROUNDS_DEADLINE has passed since the turn started: it raises
# DeadlineExceededError instead, keeping the turn within the conversation lock (see the time budget
# in AutomatoAgents::Llm::OpenRouterProvider).
class AutomatoAgents::Tools::Base < Agents::Tool
  # status: what the call did, for the trace; message: what the model reads; details: more of the
  # trace (e.g. the label applied).
  Result = Struct.new(:status, :message, :details, keyword_init: true)

  # run: of the turn. conversation: where the tool acts, nil in the playground. simulated: records
  # without acting (the playground). config: the AgentTools of the version.
  def initialize(run:, conversation:, simulated:, config:)
    super()
    @run = run
    @conversation = conversation
    @simulated = simulated
    @config = config
  end

  # The name the model calls the tool by, in pt-BR like the rest of what it reads.
  def name
    self.class::NAME
  end

  # One line for the agent instructions (Agents::Builder): when to call the tool.
  def instruction
    self.class::INSTRUCTION
  end

  # ai-agents calls it with the arguments of the model, which may miss or add keys.
  def perform(_tool_context, **arguments)
    started_at = Time.current
    ensure_within_deadline!
    result = call_tool(arguments)
    record_step(arguments, trace_output(result), started_at)
    result.message
  rescue StandardError => e
    record_step(arguments, { 'error' => e.class.name, 'message' => e.message }, started_at)
    raise
  end

  private

  # Returns a Result. Acts unless @simulated.
  def call_tool(_arguments)
    raise NotImplementedError, "#{self.class.name} must implement #call_tool"
  end

  def ensure_within_deadline!
    elapsed = Time.current - @run.started_at
    return if elapsed < AutomatoAgents::Agents::Execution::TOOL_ROUNDS_DEADLINE

    raise AutomatoAgents::Tools::DeadlineExceededError, "no tool call after #{elapsed.round} s of the turn"
  end

  def trace_output(result)
    output = { 'status' => result.status, **result.details.to_h.stringify_keys }
    @simulated ? output.merge('simulated' => true) : output
  end

  def record_step(arguments, output, started_at)
    @run.add_step!(
      kind: 'tool_call',
      name: name,
      input: arguments.stringify_keys,
      output: output,
      duration_ms: ((Time.current - started_at) * 1000).round
    )
  end
end
