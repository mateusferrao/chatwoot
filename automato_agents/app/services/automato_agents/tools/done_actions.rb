# The actions the agent already did in the conversation of a run, from the tool_call steps of the
# earlier runs of that conversation, whatever their status (an action applied in a run that failed
# afterwards was applied all the same; in the playground, of the same session, where the simulated
# calls count as done there): only the calls that applied something (APPLIED), not the refused,
# invalid or failed ones. The agent gets them as data in its instructions (Agents::Builder), so
# it does not write the same note or set the same priority again in every turn. The calls of the
# run itself are already in its chat.
class AutomatoAgents::Tools::DoneActions
  APPLIED = %w[applied already_present written saved updated unchanged set].freeze
  # The latest calls read; older ones are left out.
  LIMIT = 20

  # The summary of each action (Tools::Base.done_summary), oldest first, without repeats.
  def self.of(run)
    steps = AutomatoAgents::Step.where(run: earlier_runs(run), kind: 'tool_call', name: tool_names)
                                .where(status.in(APPLIED))
                                .order(id: :desc).limit(LIMIT).to_a
    steps.reverse.map { |step| tool_of(step).done_summary(step.output) }.uniq
  end

  def self.earlier_runs(run)
    runs = if run.conversation_id
             AutomatoAgents::Run.where(conversation_id: run.conversation_id)
           else
             AutomatoAgents::Run.where(playground_session_id: run.playground_session_id)
           end
    runs.where.not(id: run.id)
  end

  def self.tool_names
    AutomatoAgents::Tools::Registry::TOOLS.values.map { |tool| tool::NAME }
  end

  # output->>'status' of a step (also read by Tools::Base for the calls of its own run).
  def self.status
    Arel::Nodes::InfixOperation.new('->>', AutomatoAgents::Step.arel_table[:output], Arel::Nodes.build_quoted('status'))
  end

  def self.tool_of(step)
    AutomatoAgents::Tools::Registry::TOOLS.fetch(AutomatoAgents::Tools::Registry.key_of(step.name))
  end
  private_class_method :earlier_runs, :tool_names, :tool_of
end
