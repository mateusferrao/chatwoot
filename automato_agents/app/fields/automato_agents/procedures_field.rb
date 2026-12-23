require 'administrate/field/base'

# The form procedures of an agent version (AutomatoAgents::Procedure), typed as JSON in a text area
# (the list, with one procedure at most), and shown as a readable summary: the fields, their types
# and the actions of on_complete. .stored_value turns the posted text into the stored list.
class AutomatoAgents::ProceduresField < Administrate::Field::Base
  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  # posted: the text of the form (blank strings already nil). Text that is not JSON is kept as
  # posted, for the version validation to reject (AutomatoAgents::ProceduresValidator).
  def self.stored_value(posted)
    return [] if posted.blank?

    JSON.parse(posted)
  rescue JSON::ParserError
    posted
  end

  # The text for the form: the stored list as indented JSON (blank without procedures), or the text
  # posted when it was not JSON.
  def json
    return data if data.is_a?(String)

    Array(data).empty? ? '' : JSON.pretty_generate(data)
  end

  # The procedures, for the show page.
  def procedures
    Array(data).select { |procedure| procedure.is_a?(Hash) }.map { |procedure| AutomatoAgents::Procedure.new(procedure) }
  end

  def destination_name(procedure)
    AutomatoAgents::HandoffRulesField.destination_name(procedure.handoff_destination, resource.team&.account)
  end
end
