# The actions the agent already did in the conversation of a run, from the tool_call steps of the
# earlier runs of that conversation, whatever their status (an action applied in a run that failed
# afterwards was applied all the same; in the playground, of the same session, where the simulated
# calls count as done there): only the calls that applied something (APPLIED), not the refused,
# invalid or failed ones. The agent gets them as data in its instructions (Agents::Builder), so
# it does not write the same note or set the same priority again in every turn, and a call the
# same as one of them (the same tool and arguments) applies nothing again (Tools::Base, status
# already_done). The calls of the run itself are already in its chat. Read once per turn
# (Run#done_actions).
class AutomatoAgents::Tools::DoneActions
  APPLIED = %w[applied already_present written saved updated unchanged set].freeze
  # The latest calls read; older ones are left out.
  LIMIT = 20

  # output->>'status' of a step (also read by Tools::Base for the calls of its own run).
  def self.status
    Arel::Nodes::InfixOperation.new('->>', AutomatoAgents::Step.arel_table[:output], Arel::Nodes.build_quoted('status'))
  end

  def initialize(run)
    @run = run
  end

  # The summary of each action (Tools::Base.done_summary), oldest first, without repeats.
  def summaries
    steps.map { |step| tool_of(step).done_summary(step.output) }.uniq
  end

  # Whether an earlier turn applied the call of tool_name with these arguments (string keys).
  def include?(tool_name, arguments)
    steps.any? { |step| step.name == tool_name && step.input == arguments }
  end

  private

  def steps
    @steps ||= AutomatoAgents::Step.where(run: earlier_runs, kind: 'tool_call', name: tool_names)
                                   .where(self.class.status.in(APPLIED))
                                   .order(id: :desc).limit(LIMIT).to_a.reverse
  end

  def earlier_runs
    runs = if @run.conversation_id
             AutomatoAgents::Run.where(conversation_id: @run.conversation_id)
           else
             AutomatoAgents::Run.where(playground_session_id: @run.playground_session_id)
           end
    runs.where.not(id: @run.id)
  end

  def tool_names
    AutomatoAgents::Tools::Registry::TOOLS.values.map { |tool| tool::NAME }
  end

  def tool_of(step)
    AutomatoAgents::Tools::Registry::TOOLS.fetch(AutomatoAgents::Tools::Registry.key_of(step.name))
  end
end
