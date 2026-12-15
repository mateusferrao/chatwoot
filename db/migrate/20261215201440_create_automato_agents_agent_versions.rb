class CreateAutomatoAgentsAgentVersions < ActiveRecord::Migration[8.0]
  def change
    create_table :automato_agents_agent_versions do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :team, null: false, index: false, foreign_key: { to_table: :automato_agents_teams, on_delete: :cascade }
      t.integer :number, null: false
      t.string :display_name, null: false
      t.text :persona
      t.text :tone
      t.text :instructions
      t.text :greeting
      t.integer :max_response_chars
      t.string :model
      t.text :note
      t.bigint :author_id
      t.timestamps
    end

    add_index :automato_agents_agent_versions, [:team_id, :number], unique: true
  end
end
