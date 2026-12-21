# Monthly AI budget of an account, in BRL: the LLM usage recorded in the current calendar
# month of São Paulo, converted with the account dollar rate. Accounts without a budget are
# never exceeded. The playground turns (runs of a playground session, a tool of the Automato team)
# stay in the ledger but out of the budget, so testing an agent never changes how the real
# conversations of the account are answered.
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

  def spent_brl
    @spent_brl ||= spent_usd * @setting.usd_brl_rate
  end

  private

  # Uses the [account_id, created_at] index of the usage ledger; the run of each entry is joined
  # by its primary key. Entries without a run (knowledge base ingestion) count.
  def spent_usd
    AutomatoAgents::UsageEntry.left_joins(:run)
                              .where(account_id: @account.id, created_at: Time.current.in_time_zone(TIME_ZONE).all_month)
                              .where(automato_agents_runs: { playground_session_id: nil })
                              .sum(:cost_usd)
  end
end
