# A tool the agent of a turn may call (an Agents::Tool of ai-agents, built for the turn by
# AutomatoAgents::Tools::Registry). The model chooses the arguments; the tool checks them in code
# against the configuration of the version (AgentTools) before acting, so a value out of the list
# is never applied. In the playground the tool is simulated: it checks the arguments and records
# what it would do, without acting.
#
# Each call is recorded as a tool_call step of the run: the arguments, the result (with
# simulated: true in the playground) and the duration. An unexpected error is recorded in the step
# and raised, so the turn takes its failure path. Past the tool rounds deadline, the tool is not
# called at all (Agents::RoundGuard). In a conversation, each call first checks that the team
# still answers it (Run#still_served?): once a person took over in the middle of the turn, nothing
# is applied and the model is told so. A call the turn already applied (the same tool with the same
# arguments; for a tool done once per turn, any earlier call, ONCE_PER_TURN) applies nothing again,
# and the model is told it is done (status duplicate), as a model that calls one tool per response
# sometimes repeats one. A call the same as an action of an earlier turn of the conversation (or of
# the playground session), as the agent instructions list them (Run#done_actions, read once),
# applies nothing again either (status already_done), except for the tools a new call of which may
# bring something new (DONE_BEFORE_SKIPS false, e.g. a note). The actions of a completed form procedure are done through these tools
# too, by the code (Procedures::Completion): their steps are marked procedure: true.
class AutomatoAgents::Tools::Base < Agents::Tool
  # status: what the call did, for the trace; message: what the model reads; details: more of the
  # trace (e.g. the label applied).
  Result = Struct.new(:status, :message, :details, keyword_init: true)
  # Whether the tool acts once per turn, whatever the arguments (e.g. the private note).
  ONCE_PER_TURN = false
  # Whether a call the same as an action of an earlier turn applies nothing (already_done).
  DONE_BEFORE_SKIPS = true
  # The statuses of a call that did nothing new (no action, no field recorded), with the repeated
  # refusals of a procedure field: a response whose calls all end so makes no progress
  # (Agents::RoundGuard).
  NO_PROGRESS_STATUSES = %w[duplicate already_done not_asked already_recorded].freeze

  attr_reader :run

  # run: of the turn. conversation: where the tool acts, nil in the playground. simulated: records
  # without acting (the playground). config: the AgentTools of the version (or of the procedure
  # action). by_procedure: called by the code to complete a procedure, not by the model.
  def initialize(run:, conversation:, simulated:, config:, by_procedure: false)
    super()
    @run = run
    @conversation = conversation
    @simulated = simulated
    @config = config
    @by_procedure = by_procedure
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

  # What a call the step output tells as applied (not refused nor invalid), in pt-BR for the
  # agent instructions (AutomatoAgents::Tools::DoneActions), e.g. "prioridade urgent".
  def self.done_summary(_output)
    raise NotImplementedError, "#{name} must implement .done_summary"
  end

  # ai-agents calls it with the arguments of the model, which may miss or add keys.
  def perform(_tool_context, **arguments)
    started_at = Time.current
    result = if done_in_turn?(arguments)
               duplicate
             elsif done_before?(arguments)
               already_done
             elsif @simulated || @run.still_served?
               call_tool(arguments)
             else
               not_served
             end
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

  # An earlier call of the run applied the same (AutomatoAgents::Tools::DoneActions::APPLIED). The
  # actions of a completed procedure are the code's: always done, even after a call of the model.
  def done_in_turn?(arguments)
    return false if @by_procedure

    applied = @run.steps.where(kind: 'tool_call', name: name)
                  .where(AutomatoAgents::Tools::DoneActions.status.in(AutomatoAgents::Tools::DoneActions::APPLIED))
    self.class::ONCE_PER_TURN ? applied.exists? : applied.pluck(:input).include?(arguments.stringify_keys)
  end

  def done_before?(arguments)
    return false if @by_procedure || !self.class::DONE_BEFORE_SKIPS

    @run.done_actions.include?(name, arguments.stringify_keys)
  end

  def already_done
    Result.new(status: 'already_done', message: 'Esta ação já foi feita antes nesta conversa: nada foi feito de novo. Não a chame outra vez.')
  end

  def duplicate
    Result.new(status: 'duplicate', message: 'Esta ação já foi feita neste turno: nada foi feito de novo. Não a chame outra vez.')
  end

  def not_served
    Result.new(status: 'not_served', message: 'Uma pessoa da equipe assumiu a conversa: nada foi aplicado. Não chame mais ferramentas.')
  end

  def account_text(text, max_chars)
    AutomatoAgents::Tools::AccountText.clean(text, max_chars)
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
    output['procedure'] = true if @by_procedure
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
