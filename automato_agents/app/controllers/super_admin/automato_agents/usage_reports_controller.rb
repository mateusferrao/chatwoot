# The AI costs report, read-only: what the AI calls of a period cost the Automato (USD) and what it
# charged for them (BRL, with the spread of each account), with the estimated margin, by kind, origin
# and account (AutomatoAgents::Usage::Report). Filters by account (any account; the select lists the
# ones with the agents layer configured and the ones with entries in the period) and period (days in
# AutomatoAgents::Budget::TIME_ZONE, both ends inclusive; the current month by default).
class SuperAdmin::AutomatoAgents::UsageReportsController < SuperAdmin::AutomatoAgents::ApplicationController
  InvalidFilterError = Class.new(StandardError)
  FILTERS = %i[account_id from to].freeze

  before_action -> { require_scalar_params(*FILTERS) }
  rescue_from InvalidFilterError, Date::Error, with: :invalid_filter
  helper ::AutomatoAgents::UsageReportHelper

  def index
    account = filter_account
    report = ::AutomatoAgents::Usage::Report.new(days: filter_days, account_id: account&.id)
    render locals: { report: report, account: account, accounts: filter_accounts(report, account) }
  end

  private

  def filter_account
    return if params[:account_id].blank?

    account_id = Integer(params[:account_id], 10, exception: false)
    (account_id && Account.find_by(id: account_id)) || raise(InvalidFilterError)
  end

  def filter_days
    month = ::AutomatoAgents::Usage::Report.current_month
    from = params[:from].present? ? Date.iso8601(params[:from]) : month.first
    to = params[:to].present? ? Date.iso8601(params[:to]) : month.last
    raise InvalidFilterError if from > to

    from..to
  end

  # the accounts the select offers: those with the agents layer configured and those with entries in the
  # period (with the agents layer never configured, or the account filtered)
  def filter_accounts(report, account)
    Account.where(id: ::AutomatoAgents::AccountSetting.select(:account_id))
           .or(Account.where(id: report.account_ids))
           .or(Account.where(id: account&.id))
           .order(:name)
  end

  def invalid_filter
    head :unprocessable_entity
  end
end
