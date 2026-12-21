class AddSpreadPercentToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  # The margin of the Automato over the real cost of the AI calls of the account, in percent: frozen
  # into each usage entry when it is recorded (AutomatoAgents::UsageEntry#assign_billing).
  def change
    add_column :automato_agents_account_settings, :spread_percent, :decimal, precision: 6, scale: 2, default: 0, null: false
  end
end
