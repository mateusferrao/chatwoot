# A field of a form procedure (AutomatoAgents::Procedure), read with its defaults: required unless
# it says otherwise, Procedure::DEFAULT_MAX_ATTEMPTS attempts, and a text of up to
# Procedure::DEFAULT_TEXT_MAX_CHARS characters. A choice field has its options (value and label).
# What a value of each type is lives in AutomatoAgents::Procedures::FieldValue.
class AutomatoAgents::ProcedureField
  Option = Struct.new(:value, :label)

  def initialize(data)
    @data = data
  end

  def key
    @data['key']
  end

  def label
    @data['label']
  end

  # The question the agent is suggested to ask.
  def question
    @data['question']
  end

  def type
    @data['type']
  end

  def required?
    @data['required'] != false
  end

  def max_attempts
    @data['max_attempts'] || AutomatoAgents::Procedure::DEFAULT_MAX_ATTEMPTS
  end

  def max_chars
    @data['max_chars'] || AutomatoAgents::Procedure::DEFAULT_TEXT_MAX_CHARS
  end

  def choice?
    type == 'choice'
  end

  def options
    @options ||= Array(@data['options']).select { |option| option.is_a?(Hash) }.map { |option| Option.new(option['value'], option['label']) }
  end

  def option(value)
    options.find { |option| option.value == value }
  end
end
