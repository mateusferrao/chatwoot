class AddBillingToAutomatoAgentsUsageEntries < ActiveRecord::Migration[8.0]
  # What the Automato charges for each AI call, frozen when it is recorded with the dollar rate and the
  # spread of the account (nil while the cost is unknown). The entries recorded before get the current
  # dollar rate of their account and no spread (AutomatoAgents::Usage::BillingBackfill); the columns
  # are nullable without a default, so adding them only changes metadata.
  def change
    add_column :automato_agents_usage_entries, :billed_cost_brl, :decimal, precision: 14, scale: 6
    add_column :automato_agents_usage_entries, :usd_brl_rate, :decimal, precision: 10, scale: 4
    add_column :automato_agents_usage_entries, :spread_percent, :decimal, precision: 6, scale: 2

    up_only do
      AutomatoAgents::UsageEntry.reset_column_information
      AutomatoAgents::AccountSetting.reset_column_information
      AutomatoAgents::Usage::BillingBackfill.perform
    end
  end
end
