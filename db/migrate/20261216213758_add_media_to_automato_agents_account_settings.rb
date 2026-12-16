class AddMediaToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    change_table :automato_agents_account_settings, bulk: true do |t|
      t.string :media_model, null: false, default: 'google/gemini-2.5-flash-lite'
      t.string :pdf_engine, null: false, default: 'native'
      t.integer :media_max_file_mb, null: false, default: 20
    end
  end
end
