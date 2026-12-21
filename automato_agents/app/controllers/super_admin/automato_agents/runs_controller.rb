# The trail of the agent turns (runs and their steps), read-only. The list filters by account,
# team, conversation, status and period (days in AutomatoAgents::Budget::TIME_ZONE), newest first.
class SuperAdmin::AutomatoAgents::RunsController < SuperAdmin::AutomatoAgents::ApplicationController
  InvalidFilterError = Class.new(StandardError)

  rescue_from InvalidFilterError, Date::Error, with: :invalid_filter
  helper FrontendUrlsHelper
  helper_method :filter_accounts

  private

  def scoped_resource
    runs = resource_class.includes(:account, :team, :conversation).order(id: :desc).where(run_filters)
    runs = runs.where(created_at: day_start(params[:from])..) if params[:from].present?
    runs = runs.where(created_at: ...day_start(params[:to], next_day: true)) if params[:to].present?
    runs
  end

  def run_filters
    filters = params.permit(:account_id, :team_id, :conversation_id, :status).compact_blank.to_h
    raise InvalidFilterError if filters.key?('status') && AutomatoAgents::Run::STATUSES.exclude?(filters['status'])

    filters
  end

  # "to" is the last day listed, so the period ends when the next day starts
  def day_start(value, next_day: false)
    date = Date.iso8601(value)
    date = date.next_day if next_day
    ActiveSupport::TimeZone[AutomatoAgents::Budget::TIME_ZONE].local(date.year, date.month, date.day)
  end

  # the accounts the list can filter by: those with the agents layer configured
  def filter_accounts
    Account.where(id: AutomatoAgents::AccountSetting.select(:account_id)).order(:name)
  end

  def invalid_filter
    head :unprocessable_entity
  end
end
