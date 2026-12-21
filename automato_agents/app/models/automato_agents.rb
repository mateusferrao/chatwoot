module AutomatoAgents
  # The navigation icons of the Super Admin screens of the agents layer, merged into
  # SuperAdmin::NavigationHelper::NAV_ICONS. tailwind.superadmin.config.js scans this file, so the
  # Super Admin stylesheet has these classes.
  SUPER_ADMIN_NAV_ICONS = {
    'automato_agents/account_settings' => 'i-lucide-brain-circuit',
    'automato_agents/teams' => 'i-lucide-sparkles',
    'automato_agents/agent_versions' => 'i-lucide-history',
    'automato_agents/knowledge_sources' => 'i-lucide-book-open',
    'automato_agents/runs' => 'i-lucide-scroll-text',
    'automato_agents/playground_sessions' => 'i-lucide-flask-conical',
    'automato_agents/usage_reports' => 'i-lucide-receipt-text'
  }.freeze

  def self.table_name_prefix
    'automato_agents_'
  end

  def self.enabled_for?(account)
    AutomatoAgents::AccountSetting.exists?(account_id: account.id, enabled: true)
  end
end
