class AddHistoryMessagesLimitToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    add_column :automato_agents_account_settings, :history_messages_limit, :integer, null: false, default: 20
  end
end
