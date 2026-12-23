# The value the model gives for a custom attribute (AutomatoAgents::Tools::SetAttribute), checked
# and converted by the display type of its definition (CustomAttributeDefinition), in the shape
# the Chatwoot dashboard reads it: text and link as strings, a number as a number, a list value
# as written in the definition, a checkbox as a boolean. Currency and percent (not offered by the
# dashboard) read as numbers.
#
# A date is stored as noon UTC of the day in ISO 8601: the dashboard shows it with
# new Date(value) in the browser time zone, where UTC midnight would read as the day before in
# Brazil (UTC-3), and noon UTC is the same day from UTC-11 to UTC+11; the filters and automations
# cast it with ::date, which keeps the day.
#
# A text with a regex_pattern (the dashboard's optional check, stored as "/source/flags") must
# match it, as in the dashboard; the regex runs with a timeout, and one that does not compile is
# left out, as if there were none.
class AutomatoAgents::Tools::AttributeValue
  TEXT_MAX_CHARS = 500
  LINK_MAX_CHARS = 2_000
  NUMBER_TYPES = %w[number currency percent].freeze
  NUMBER = /\A-?\d+(\.\d+)?\z/
  DATE = /\A\d{4}-\d{2}-\d{2}\z/
  # "/source/flags", as the dashboard stores a regex_pattern (getRegexp in Validators.js).
  JS_REGEX = %r{\A/(.*)/([a-z]*)\z}m
  REGEX_TIMEOUT = 0.1
  # The account texts shown to the model (list values, format cue).
  SHOWN_MAX_CHARS = 100
  # What #cast returns for a value that is not of the type (false and nil can be valid values).
  INVALID = Object.new.freeze

  def initialize(definition)
    @definition = definition
  end

  # What a value of the attribute looks like, in pt-BR for the model.
  def format_hint
    case type
    when 'text' then text_hint
    when *NUMBER_TYPES then 'número, com ponto antes dos decimais (ex.: 42 ou 3.5)'
    when 'list' then "um destes valores, escrito exatamente assim: #{shown_options.join(', ')}"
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

  def shown_options
    options.map { |option| AutomatoAgents::Tools::AccountText.clean(option, SHOWN_MAX_CHARS) }
  end

  def text_hint
    hint = "texto de até #{TEXT_MAX_CHARS} caracteres"
    return hint unless pattern

    cue = @definition.regex_cue.presence || "a expressão regular #{@definition.regex_pattern}"
    "#{hint}, em uma linha, no formato: #{AutomatoAgents::Tools::AccountText.clean(cue, SHOWN_MAX_CHARS)}"
  end

  # The regex_pattern of the definition, nil without one or when it does not compile.
  def pattern
    return @pattern if defined?(@pattern)

    match = JS_REGEX.match(@definition.regex_pattern.to_s)
    @pattern = match && Regexp.new(match[1], match[2].include?('i') ? Regexp::IGNORECASE : 0, timeout: REGEX_TIMEOUT)
  rescue RegexpError
    @pattern = nil
  end

  # In Ruby ^ and $ match at any line, in JavaScript (without the m flag) only at the ends: a value
  # checked by a pattern has a single line.
  def matches_pattern?(value)
    pattern.nil? || (value.exclude?("\n") && pattern.match?(value))
  rescue Regexp::TimeoutError
    false
  end

  # A JSON scalar as text, nil for anything else (a list, an object, null).
  def scalar_text(raw)
    raw.to_s.strip if [String, Numeric, TrueClass, FalseClass].any? { |kind| raw.is_a?(kind) }
  end

  def text(raw)
    value = scalar_text(raw)
    value.present? && value.length <= TEXT_MAX_CHARS && matches_pattern?(value) ? value : INVALID
  end

  def number(raw)
    return raw if raw.is_a?(Integer) || (raw.is_a?(Float) && raw.finite?)

    value = scalar_text(raw).to_s
    return INVALID unless value.match?(NUMBER)

    value.include?('.') ? Float(value) : Integer(value, 10)
  end

  def list_value(raw)
    value = scalar_text(raw).to_s
    options.find { |option| option.casecmp?(value) || AutomatoAgents::Tools::AccountText.clean(option, SHOWN_MAX_CHARS).casecmp?(value) } || INVALID
  end

  def checkbox(raw)
    return raw if [true, false].include?(raw)

    { 'true' => true, 'false' => false }.fetch(scalar_text(raw).to_s.downcase, INVALID)
  end

  def date(raw)
    value = scalar_text(raw).to_s
    return INVALID unless value.match?(DATE)

    "#{Date.strptime(value, '%Y-%m-%d').iso8601}T12:00:00.000Z"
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
