class AddKnowledgeSearchToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    change_table :automato_agents_account_settings, bulk: true do |t|
      t.integer :knowledge_top_k, null: false, default: 5
      t.decimal :knowledge_min_similarity, precision: 3, scale: 2, null: false, default: 0.3
      t.text :unknown_answer_guide, null: false,
                                    default: 'Diga que vai confirmar com a equipe e siga entendendo a necessidade do cliente.'
    end
  end
end
