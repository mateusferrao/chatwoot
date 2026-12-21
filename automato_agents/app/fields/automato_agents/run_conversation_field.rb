require 'administrate/field/base'

# Where an agent turn ran: its conversation, linked to it in the dashboard (the Super Admin has no
# conversation page), or its playground session, linked to the session page.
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

  def playground_session
    resource.playground_session
  end
end
