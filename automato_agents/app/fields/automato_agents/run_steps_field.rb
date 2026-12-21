require 'administrate/field/base'

# The steps of an agent turn, in order, with what each one received and returned.
class AutomatoAgents::RunStepsField < Administrate::Field::Base
  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  def pretty(json)
    json.blank? ? '' : JSON.pretty_generate(json)
  end
end
