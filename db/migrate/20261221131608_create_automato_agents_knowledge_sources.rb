class CreateAutomatoAgentsKnowledgeSources < ActiveRecord::Migration[8.0]
  def change
    create_table :automato_agents_knowledge_sources do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :team, null: false, foreign_key: { to_table: :automato_agents_teams, on_delete: :cascade }
      t.string :kind, null: false
      t.string :title, null: false
      t.text :answer
      t.string :status, null: false, default: 'pending'
      t.text :error_message
      t.text :extracted_text
      t.integer :chunks_count, null: false, default: 0
      t.string :embedding_model
      t.datetime :processed_at
      t.timestamps
    end
  end
end
