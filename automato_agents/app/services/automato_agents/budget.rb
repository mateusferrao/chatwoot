# Monthly AI budget of an account, in BRL: what the Automato charged for the AI calls recorded in the
# current calendar month of São Paulo (AutomatoAgents::UsageEntry#billed_cost_brl, the real cost plus
# the spread at the dollar rate frozen in each entry). Accounts without a budget are never exceeded.
# Entries of an unknown cost are not billed, and the playground turns (a tool of the Automato team)
# are billed zero, so they stay in the ledger but out of the budget: testing an agent never changes
# how the real conversations of the account are answered.
class AutomatoAgents::Budget
  TIME_ZONE = 'America/Sao_Paulo'.freeze

  def initialize(account)
    @account = account
    @setting = AutomatoAgents::AccountSetting.for(account)
  end

  def status
    return :ok if @setting.monthly_budget_brl.nil?

    spent_brl >= @setting.monthly_budget_brl ? :exceeded : :ok
  end

  # Uses the [account_id, created_at] index of the usage ledger.
  def spent_brl
    @spent_brl ||= AutomatoAgents::UsageEntry.where(account_id: @account.id, created_at: Time.current.in_time_zone(TIME_ZONE).all_month)
                                             .sum(:billed_cost_brl)
  end
end
