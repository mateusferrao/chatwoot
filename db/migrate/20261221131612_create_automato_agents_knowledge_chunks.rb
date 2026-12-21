class CreateAutomatoAgentsKnowledgeChunks < ActiveRecord::Migration[8.0]
  def change
    create_table :automato_agents_knowledge_chunks do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :team, null: false, foreign_key: { to_table: :automato_agents_teams, on_delete: :cascade }
      t.references :knowledge_source, null: false, foreign_key: { to_table: :automato_agents_knowledge_sources, on_delete: :cascade }
      t.integer :position, null: false
      t.text :content, null: false
      t.vector :embedding, limit: 1536
      t.string :embedding_model
      t.timestamps
    end

    add_index :automato_agents_knowledge_chunks, :embedding, using: :hnsw, opclass: :vector_cosine_ops
    # full-text search in Portuguese (slice 1.6)
    add_index :automato_agents_knowledge_chunks, "to_tsvector('portuguese', content)",
              using: :gin, name: 'index_automato_agents_knowledge_chunks_on_content_fts'
  end
end
