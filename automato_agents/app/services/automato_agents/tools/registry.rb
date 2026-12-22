# The tools of the module, by the key the version turns them on with (AgentTools), and the ones a
# turn gives the agent: those on in its version with something to do (Base#available?), built for
# the turn (AutomatoAgents::Tools::Base).
class AutomatoAgents::Tools::Registry
  TOOLS = {
    'add_label' => AutomatoAgents::Tools::AddLabel,
    'private_note' => AutomatoAgents::Tools::PrivateNote,
    'set_attribute' => AutomatoAgents::Tools::SetAttribute,
    'update_contact' => AutomatoAgents::Tools::UpdateContact,
    'set_priority' => AutomatoAgents::Tools::SetPriority
  }.freeze

  # version: whose tools are on, nil for a team without a version (no tools). conversation: nil in
  # the playground, where simulated is true.
  def self.for(version, run:, conversation:, simulated:)
    config = AutomatoAgents::AgentTools.new(version&.tools)
    tools = config.enabled_tools.map do |tool|
      TOOLS.fetch(tool).new(run: run, conversation: conversation, simulated: simulated, config: config)
    end
    tools.select(&:available?)
  end

  # The key of the tool the model calls by tool_name (a tool_call step name), nil if none.
  def self.key_of(tool_name)
    TOOLS.find { |_key, tool| tool_name == tool::NAME }&.first
  end
end
