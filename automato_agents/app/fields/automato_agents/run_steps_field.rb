require 'administrate/field/base'

# The steps of an agent turn, in order, with what each one received and returned.
class AutomatoAgents::RunStepsField < Administrate::Field::Base
  # The marks of a tool_call step output, by the text that tells them.
  MARKS = { 'truncated' => 'truncated', 'repeated' => 'repeated', 'procedure' => 'by_procedure', 'simulated' => 'simulated' }.freeze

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
  # passed that tells the call apart (Base.trace_value; none for a note) and what the call did
  # (with the attempts of a procedure field), a text cut at the limit of its field, done by the code
  # to complete a procedure, simulated in the playground. Also shown by the playground.
  def self.tool_call_summary(step)
    scope = 'automato_agents.super_admin.tool_calls'
    key = AutomatoAgents::Tools::Registry.key_of(step.name)
    tool = key ? I18n.t("automato_agents.tools.#{key}") : step.name
    value = trace_value(step, key)
    summary = if value.nil?
                I18n.t("#{scope}.summary_without_value", tool: tool, status: status(step, scope))
              else
                I18n.t("#{scope}.summary", tool: tool, value: value, status: status(step, scope))
              end
    marks = MARKS.filter_map { |mark, text| I18n.t("#{scope}.#{text}") if step.output[mark] }
    [summary, *marks].join(' ')
  end

  def self.status(step, scope)
    output = step.output
    return I18n.t("#{scope}.error", error: output['error']) if output['error']

    I18n.t("#{scope}.statuses.#{output['status']}", attempts: output['attempts'], max_attempts: output['max_attempts'])
  end

  # A step of a tool no longer registered shows all its arguments.
  def self.trace_value(step, key)
    key ? AutomatoAgents::Tools::Registry.tool(key).trace_value(step.input) : step.input.to_h.values.join(', ')
  end
  private_class_method :status, :trace_value

  def tool_call_summary(step)
    self.class.tool_call_summary(step)
  end
end
