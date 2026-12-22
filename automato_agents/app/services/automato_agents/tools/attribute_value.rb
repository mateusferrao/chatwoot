# The value the model gives for a custom attribute (AutomatoAgents::Tools::SetAttribute), checked
# and converted by the display type of its definition (CustomAttributeDefinition), in the shape
# the Chatwoot dashboard stores it: text and link as strings, a number as a number, a list value
# as written in the definition, a checkbox as a boolean, a date as the UTC midnight of the day in
# ISO 8601. Currency and percent (not offered by the dashboard) read as numbers.
class AutomatoAgents::Tools::AttributeValue
  TEXT_MAX_CHARS = 500
  LINK_MAX_CHARS = 2_000
  NUMBER_TYPES = %w[number currency percent].freeze
  NUMBER = /\A-?\d+(\.\d+)?\z/
  DATE = /\A\d{4}-\d{2}-\d{2}\z/
  # What #cast returns for a value that is not of the type (false and nil can be valid values).
  INVALID = Object.new.freeze

  def initialize(definition)
    @definition = definition
  end

  # What a value of the attribute looks like, in pt-BR for the model.
  def format_hint
    case type
    when 'text' then "texto de até #{TEXT_MAX_CHARS} caracteres"
    when *NUMBER_TYPES then 'número, com ponto antes dos decimais (ex.: 42 ou 3.5)'
    when 'list' then "um destes valores, escrito exatamente assim: #{options.join(', ')}"
    when 'checkbox' then 'true ou false'
    when 'date' then 'data no formato AAAA-MM-DD (ex.: 2026-12-22)'
    when 'link' then "endereço que começa com http:// ou https://, de até #{LINK_MAX_CHARS} caracteres"
    end
  end

  # The value to store, or INVALID. raw: the argument of the model, a string or another JSON scalar.
  def cast(raw)
    case type
    when 'text' then text(raw)
    when *NUMBER_TYPES then number(raw)
    when 'list' then list_value(raw)
    when 'checkbox' then checkbox(raw)
    when 'date' then date(raw)
    when 'link' then link(raw)
    else INVALID
    end
  end

  private

  def type
    @definition.attribute_display_type
  end

  def options
    Array(@definition.attribute_values).map(&:to_s)
  end

  # A JSON scalar as text, nil for anything else (a list, an object, null).
  def scalar_text(raw)
    raw.to_s.strip if [String, Numeric, TrueClass, FalseClass].any? { |kind| raw.is_a?(kind) }
  end

  def text(raw)
    value = scalar_text(raw)
    value.present? && value.length <= TEXT_MAX_CHARS ? value : INVALID
  end

  def number(raw)
    return raw if raw.is_a?(Integer) || (raw.is_a?(Float) && raw.finite?)

    value = scalar_text(raw).to_s
    return INVALID unless value.match?(NUMBER)

    value.include?('.') ? Float(value) : Integer(value, 10)
  end

  def list_value(raw)
    value = scalar_text(raw).to_s
    options.find { |option| option.casecmp?(value) } || INVALID
  end

  def checkbox(raw)
    return raw if [true, false].include?(raw)

    { 'true' => true, 'false' => false }.fetch(scalar_text(raw).to_s.downcase, INVALID)
  end

  def date(raw)
    value = scalar_text(raw).to_s
    return INVALID unless value.match?(DATE)

    "#{Date.strptime(value, '%Y-%m-%d').iso8601}T00:00:00.000Z"
  rescue Date::Error
    INVALID
  end

  def link(raw)
    value = scalar_text(raw).to_s
    return INVALID if value.length > LINK_MAX_CHARS

    uri = URI.parse(value)
    uri.is_a?(URI::HTTP) && uri.host.present? ? value : INVALID
  rescue URI::InvalidURIError
    INVALID
  end
end
