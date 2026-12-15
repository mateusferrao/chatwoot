class AddDebounceSecondsToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    add_column :automato_agents_account_settings, :debounce_seconds, :integer, null: false, default: 8
  end
end
