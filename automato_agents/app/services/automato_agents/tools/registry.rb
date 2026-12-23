# The tools of the module, by the key the version turns them on with (AgentTools), and the ones a
# turn gives the agent: those on in its version with something to do (Base#available?), built for
# the turn (AutomatoAgents::Tools::Base), plus the tool that records the fields of the form
# procedure of the version while it is open (PROCEDURE_TOOLS, not turned on by AgentTools). While
# a procedure with a note template is open the model gets no private note tool
# (HIDDEN_BY_PROCEDURE): the completion writes the note of the procedure (Procedures::Completion),
# so the turn that completes it writes one note, not one of the model too. A procedure without a
# note template leaves the tool to the model.
class AutomatoAgents::Tools::Registry
  TOOLS = {
    'add_label' => AutomatoAgents::Tools::AddLabel,
    'private_note' => AutomatoAgents::Tools::PrivateNote,
    'set_attribute' => AutomatoAgents::Tools::SetAttribute,
    'update_contact' => AutomatoAgents::Tools::UpdateContact,
    'set_priority' => AutomatoAgents::Tools::SetPriority
  }.freeze
  PROCEDURE_TOOLS = { 'record_field' => AutomatoAgents::Tools::RecordField }.freeze
  HIDDEN_BY_PROCEDURE = %w[private_note].freeze

  # version: whose tools are on, nil for a team without a version (no tools). run: of the turn,
  # whose conversation the tools act on (none in the playground, where simulated is true).
  # customer_text: the Tools::CustomerText of the turn. procedure: the open Procedures::Progress of
  # the turn, nil without one.
  def self.for(version, run:, simulated:, customer_text:, procedure: nil)
    config = AutomatoAgents::AgentTools.new(version&.tools)
    shared = { run: run, conversation: run.conversation, simulated: simulated, config: config, customer_text: customer_text }
    tools = enabled_keys(config, procedure).map { |tool| TOOLS.fetch(tool).build(**shared) }
    tools << AutomatoAgents::Tools::RecordField.new(**shared, progress: procedure) if procedure
    tools.select(&:available?)
  end

  # The keys of the tools on in the version, without those the open procedure replaces.
  def self.enabled_keys(config, procedure)
    return config.enabled_tools unless procedure&.procedure&.note_template

    config.enabled_tools - HIDDEN_BY_PROCEDURE
  end
  private_class_method :enabled_keys

  # The key of the tool the model calls by tool_name (a tool_call step name), nil if none.
  def self.key_of(tool_name)
    TOOLS.merge(PROCEDURE_TOOLS).find { |_key, tool| tool_name == tool::NAME }&.first
  end

  # The tool of a key of TOOLS or PROCEDURE_TOOLS.
  def self.tool(key)
    TOOLS.merge(PROCEDURE_TOOLS).fetch(key)
  end
end
