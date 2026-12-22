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

  # One line on a tool_call step (AutomatoAgents::Tools::Base): the tool, the value the model
  # passed and what the call did, simulated in the playground. Also shown by the playground.
  def self.tool_call_summary(step)
    scope = 'automato_agents.super_admin.tool_calls'
    key = AutomatoAgents::Tools::Registry.key_of(step.name)
    tool = key ? I18n.t("automato_agents.tools.#{key}") : step.name
    status = step.output['error'] ? I18n.t("#{scope}.error", error: step.output['error']) : I18n.t("#{scope}.statuses.#{step.output['status']}")
    summary = I18n.t("#{scope}.summary", tool: tool, value: step.input.to_h.values.join(', '), status: status)
    step.output['simulated'] ? "#{summary} #{I18n.t("#{scope}.simulated")}" : summary
  end

  def tool_call_summary(step)
    self.class.tool_call_summary(step)
  end
end
