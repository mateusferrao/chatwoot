# The AI costs report, read-only: what the AI calls of a period cost the Automato (USD) and what it
# charged for them (BRL, with the spread of each account), with the estimated margin, by kind, origin
# and account (AutomatoAgents::Usage::Report). Filters by account and period (days in
# AutomatoAgents::Budget::TIME_ZONE, both ends inclusive; the current month by default).
class SuperAdmin::AutomatoAgents::UsageReportsController < SuperAdmin::AutomatoAgents::ApplicationController
  InvalidFilterError = Class.new(StandardError)

  rescue_from InvalidFilterError, Date::Error, with: :invalid_filter
  helper ::AutomatoAgents::UsageReportHelper
  helper_method :filter_accounts

  def index
    account = filter_account
    report = ::AutomatoAgents::Usage::Report.new(days: filter_days, account_id: account&.id)
    render locals: { report: report, account: account }
  end

  private

  def filter_account
    return if params[:account_id].blank?

    filter_accounts.find_by(id: params[:account_id]) || raise(InvalidFilterError)
  end

  def filter_days
    month = ::AutomatoAgents::Usage::Report.current_month
    from = params[:from].present? ? Date.iso8601(params[:from]) : month.first
    to = params[:to].present? ? Date.iso8601(params[:to]) : month.last
    raise InvalidFilterError if from > to

    from..to
  end

  # the accounts the report can filter by: those with the agents layer configured
  def filter_accounts
    Account.where(id: ::AutomatoAgents::AccountSetting.select(:account_id)).order(:name)
  end

  def invalid_filter
    head :unprocessable_entity
  end
end
