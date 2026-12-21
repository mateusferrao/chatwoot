require 'administrate/field/base'

# The conversation of an agent turn, linked to it in the dashboard (the Super Admin has no
# conversation page).
class AutomatoAgents::RunConversationField < Administrate::Field::Base
  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  def dashboard_path
    "accounts/#{data.account_id}/conversations/#{data.display_id}"
  end
end
