require 'administrate/base_dashboard'

# The AI costs report (SuperAdmin::AutomatoAgents::UsageReportsController) is not a record of its own:
# this dashboard only names it in the Super Admin navigation and command bar.
class AutomatoAgents::UsageReportDashboard < Administrate::BaseDashboard
  def self.resource_name(opts)
    I18n.t('automato_agents.super_admin.usage_reports.name', count: opts[:count])
  end
end
