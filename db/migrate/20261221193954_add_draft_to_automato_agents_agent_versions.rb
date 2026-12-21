class AddDraftToAutomatoAgentsAgentVersions < ActiveRecord::Migration[8.0]
  def change
    # A version saved without activating it, to be tried in the playground first.
    add_column :automato_agents_agent_versions, :draft, :boolean, null: false, default: false
  end
end
