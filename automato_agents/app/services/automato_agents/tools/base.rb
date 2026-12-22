# A tool the agent of a turn may call (an Agents::Tool of ai-agents, built for the turn by
# AutomatoAgents::Tools::Registry). The model chooses the arguments; the tool checks them in code
# against the configuration of the version (AgentTools) before acting, so a value out of the list
# is never applied. In the playground the tool is simulated: it checks the arguments and records
# what it would do, without acting.
#
# Each call is recorded as a tool_call step of the run: the arguments, the result (with
# simulated: true in the playground) and the duration. An unexpected error is recorded in the step
# and raised, so the turn takes its failure path. Past the tool rounds deadline, the tool is not
# called at all (Agents::RoundGuard).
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

  # Whether the tool has anything to do in the turn; the registry leaves it out otherwise.
  def available?
    true
  end

  # The value a tool_call step is shown by in the trace (AutomatoAgents::RunStepsField), from the
  # arguments of the model; nil shows the tool and its status only.
  def self.trace_value(input)
    input.to_h.values.join(', ')
  end

  # ai-agents calls it with the arguments of the model, which may miss or add keys.
  def perform(_tool_context, **arguments)
    started_at = Time.current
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

  # A text of the account (a label or attribute description, typed in the Chatwoot settings) as
  # data for a tool description: one line, without brackets that would open a tag of the
  # instructions (Agents::Builder::NEUTRAL_BRACKETS), and short.
  def account_text(text, max_chars)
    text.to_s.squish.tr(*AutomatoAgents::Agents::Builder::NEUTRAL_BRACKETS).truncate(max_chars)
  end

  # Chatwoot names the author of the activity messages of a conversation change (e.g. "set the
  # priority to urgent") after Current.user, which is the bot itself when a bot changes the
  # conversation through the API with its token (AccessTokenAuthHelper). The change is made as the
  # team bot the same way, and Current.user is restored afterwards.
  def as_team_bot
    previous_user = Current.user
    Current.user = @run.team.agent_bot
    yield
  ensure
    Current.user = previous_user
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
