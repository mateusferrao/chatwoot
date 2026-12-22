class AddToolsToAutomatoAgentsAgentVersions < ActiveRecord::Migration[8.0]
  def change
    # The tools (actions) the agent of the version may call (AutomatoAgents::AgentTools); they travel with the version.
    add_column :automato_agents_agent_versions, :tools, :jsonb, null: false, default: {}
  end
end
