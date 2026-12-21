# The AI costs of a period (days of AutomatoAgents::Budget::TIME_ZONE, both ends inclusive), of one
# account or all of them, read from the usage ledger (AutomatoAgents::UsageEntry): the totals and the
# same sums by kind, origin and account. Each one is a single aggregate query over the period; no
# entry is loaded.
class AutomatoAgents::Usage::Report
  # cost_brl: the real cost at the dollar rate frozen in each entry. margin_brl: what was charged above
  # it (negative for the playground, which costs the Automato and is charged zero). unbilled_calls: entries
  # of a known cost without a charge, recorded by code older than the billing (a deploy window); they are
  # out of the charge and the budget until AutomatoAgents::Usage::BillingBackfill runs again.
  Row = Data.define(:key, :calls, :input_tokens, :output_tokens, :cost_usd, :billed_brl, :cost_brl, :unknown_cost_calls,
                    :unbilled_calls) do
    def margin_brl
      billed_brl - cost_brl
    end
  end

  attr_reader :days

  # The days of the current month in São Paulo.
  def self.current_month
    Time.current.in_time_zone(AutomatoAgents::Budget::TIME_ZONE).to_date.all_month
  end

  # days: a range of dates; account_id: nil for all the accounts.
  def initialize(days:, account_id: nil)
    @days = days
    zone = AutomatoAgents::Budget::TIME_ZONE
    period = days.first.in_time_zone(zone)...days.last.next_day.in_time_zone(zone)
    @entries = AutomatoAgents::UsageEntry.where(created_at: period)
    @entries = @entries.where(account_id: account_id) if account_id
  end

  def totals
    row(nil, @entries.pick(*sums))
  end

  def by_kind
    rows(@entries.group(table[:kind]).order(table[:kind]), table[:kind])
  end

  def by_origin
    origin = AutomatoAgents::UsageEntry.origin_expression
    rows(@entries.left_joins(:run).group(origin).order(origin), origin)
  end

  # The accounts with entries in the period (of the account asked for, when there is one), as a subquery.
  def account_ids
    @entries.select(:account_id)
  end

  # Keyed by [account_id, account name], by name.
  def by_account
    name = Account.arel_table[:name]
    rows(@entries.joins(:account).group(table[:account_id], name).order(name, table[:account_id]), table[:account_id], name)
  end

  private

  def rows(relation, *keys)
    relation.pluck(*keys, *sums).map do |values|
      key = values.first(keys.size)
      row(keys.one? ? key.first : key, values.drop(keys.size))
    end
  end

  def row(key, values)
    calls, input_tokens, output_tokens, cost_usd, billed_brl, cost_brl, priced_calls, billed_calls = values
    Row.new(key: key, calls: calls, input_tokens: input_tokens.to_i, output_tokens: output_tokens.to_i,
            cost_usd: cost_usd.to_d, billed_brl: billed_brl.to_d, cost_brl: cost_brl.to_d,
            unknown_cost_calls: calls - priced_calls, unbilled_calls: priced_calls - billed_calls)
  end

  # The values of a row, in the order #row reads them. COUNT(cost_usd) counts the entries of a known cost
  # and COUNT(billed_cost_brl) the charged ones (only entries of a known cost are charged).
  def sums
    [
      Arel.star.count,
      table[:input_tokens].sum,
      table[:output_tokens].sum,
      table[:cost_usd].sum,
      table[:billed_cost_brl].sum,
      (table[:cost_usd] * table[:usd_brl_rate]).sum,
      table[:cost_usd].count,
      table[:billed_cost_brl].count
    ]
  end

  def table
    AutomatoAgents::UsageEntry.arel_table
  end
end
