require 'administrate/field/base'

# The active agent version of a team, on the team page, with the links to configure the agent
# (a new version, prefilled with the active one), to the team versions, its knowledge base and its
# turns, and the button that opens a playground session with the active version.
class AutomatoAgents::ActiveVersionField < Administrate::Field::Base
  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  def team
    resource
  end
end
