class AddKnowledgeToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    change_table :automato_agents_account_settings, bulk: true do |t|
      t.string :embedding_model, null: false, default: 'openai/text-embedding-3-small'
      t.string :knowledge_pdf_engine, null: false, default: 'mistral-ocr'
      t.integer :knowledge_max_file_mb, null: false, default: 20
    end
  end
end
