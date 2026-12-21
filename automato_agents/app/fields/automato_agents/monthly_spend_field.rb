require 'administrate/field/base'

# The AI spend of the account in the current month of São Paulo, on the account settings page: what
# was charged (the sum the budget compares, AutomatoAgents::Budget), the real cost and the budget,
# with a link to the AI costs report of the account.
class AutomatoAgents::MonthlySpendField < Administrate::Field::Base
  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  def totals
    @totals ||= AutomatoAgents::Usage::Report.new(days: AutomatoAgents::Usage::Report.current_month, account_id: resource.account_id).totals
  end

  def monthly_budget_brl
    resource.monthly_budget_brl
  end

  def account_id
    resource.account_id
  end
end
