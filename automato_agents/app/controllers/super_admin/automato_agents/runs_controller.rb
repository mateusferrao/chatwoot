# The trail of the agent turns (runs and their steps), read-only. The list filters by account,
# team, conversation, origin (conversations or the playground), status and period (days in
# AutomatoAgents::Budget::TIME_ZONE), newest first.
class SuperAdmin::AutomatoAgents::RunsController < SuperAdmin::AutomatoAgents::ApplicationController
  InvalidFilterError = Class.new(StandardError)
  ORIGINS = %w[conversations playground].freeze

  FILTERS = %i[account_id team_id conversation_id status origin from to].freeze

  # index is Administrate's; the run page takes none of these, so checking them there changes nothing
  before_action -> { require_scalar_params(*FILTERS) }
  rescue_from InvalidFilterError, Date::Error, with: :invalid_filter
  helper FrontendUrlsHelper
  helper_method :filter_accounts

  private

  def scoped_resource
    runs = resource_class.includes(:account, :team, :conversation, :playground_session).order(id: :desc).where(run_filters)
    runs = of_origin(runs, params[:origin]) if params[:origin].present?
    runs = runs.where(created_at: day_start(params[:from])..) if params[:from].present?
    runs = runs.where(created_at: ...day_start(params[:to], next_day: true)) if params[:to].present?
    runs
  end

  def run_filters
    filters = params.permit(:account_id, :team_id, :conversation_id, :status).compact_blank.to_h
    raise InvalidFilterError if filters.key?('status') && AutomatoAgents::Run::STATUSES.exclude?(filters['status'])

    filters
  end

  def of_origin(runs, origin)
    case origin
    when 'conversations' then runs.where.not(conversation_id: nil)
    when 'playground' then runs.where.not(playground_session_id: nil)
    else raise InvalidFilterError
    end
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
