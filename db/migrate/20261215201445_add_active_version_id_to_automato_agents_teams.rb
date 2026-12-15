class AddActiveVersionIdToAutomatoAgentsTeams < ActiveRecord::Migration[8.0]
  def change
    add_reference :automato_agents_teams, :active_version, foreign_key: { to_table: :automato_agents_agent_versions, on_delete: :nullify }
  end
end
