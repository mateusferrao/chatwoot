# Bills the usage entries recorded before the billing columns existed (migration
# AddBillingToAutomatoAgentsUsageEntries): each entry with a known cost gets the current dollar rate of
# its account and no spread, and a playground entry zero (AutomatoAgents::UsageEntry#assign_billing).
# Entries already billed are left as they are, so running it again changes nothing.
class AutomatoAgents::Usage::BillingBackfill
  def self.perform
    rates = {}
    AutomatoAgents::UsageEntry.where(billed_cost_brl: nil).where.not(cost_usd: nil).includes(:account, :run).find_each do |entry|
      rates[entry.account_id] ||= AutomatoAgents::AccountSetting.for(entry.account).usd_brl_rate
      entry.assign_billing(usd_brl_rate: rates[entry.account_id], spread_percent: 0)
      entry.save!
    end
  end
end
