# What the customer wrote in the conversation: the texts the turn gives (Turn context, playground
# turn), read once, the first time a value is checked, with the name of the contact profile. A tool
# that writes a value the customer gives (an e-mail, a phone number, a CPF, a name) takes it only if
# the customer wrote it, so the model cannot write one it made up (Tools::UpdateContact,
# Tools::RecordField):
# - an e-mail: as a whole address in the text (not the start of a longer one, "carla@gmail.com"
#   in "carla@gmail.com.br", nor the end of another, "ana@x.com" in "joana@x.com"), case, accents
#   and spaces ignored ("ana@gmail. com" is "ana@gmail.com");
# - a phone number or a CPF: its digits in a run of digits of the text (spaces, dots, dashes,
#   parentheses and "+" between them ignored), with or without the country code 55; one without
#   digits ("não sei") as a text, like an e-mail, so its check can refuse it;
# - a name: each word of three letters or more in the text or in the profile name (case and
#   accents ignored).
class AutomatoAgents::Tools::CustomerText
  NAME_WORD_MIN_CHARS = 3
  # A run of digits with the usual separators of a phone number or a CPF between them.
  DIGIT_RUN = /\d[\d\s().+-]*\d|\d/
  # Around a value matched whole: no character of an e-mail address before it, and after it no
  # letter, digit or dash, nor a dot that goes on with one (".br").
  BEFORE_VALUE = '(?<![a-z0-9._%+-])'.freeze
  AFTER_VALUE = '(?![a-z0-9-]|\.[a-z0-9])'.freeze

  # profile_name: of the contact, if any. The block returns the customer texts (nil ones are left
  # out); it runs only when a value is checked, so a turn whose tools check none reads nothing.
  def initialize(profile_name: nil, &texts)
    @profile_name = profile_name.to_s
    @texts = texts
  end

  # Whether the customer wrote value, by the kind of value (email, phone, cpf or name); a value
  # of any other kind is taken as it is.
  def includes?(kind, value)
    case kind
    when 'email' then written?(value.to_s)
    when 'phone', 'cpf' then value.to_s.match?(/\d/) ? digits?(value.to_s.delete('^0-9')) : written?(value.to_s)
    when 'name' then name?(value.to_s)
    else true
    end
  end

  private

  def text
    @text ||= comparable(@texts.call.compact.join("\n"))
  end

  # The value, without its spaces, as a whole token of the text, with any spaces between its characters.
  def written?(value)
    wanted = comparable(value).gsub(/\s+/, '')
    return false if wanted.empty?

    spaced = wanted.chars.map { |char| Regexp.escape(char) }.join('\s*')
    text.match?(Regexp.new("#{BEFORE_VALUE}#{spaced}#{AFTER_VALUE}"))
  end

  def comparable(text)
    I18n.transliterate(text).downcase
  end

  def digits?(digits)
    candidates = [digits, digits.delete_prefix('55')].uniq
    digit_runs.any? { |run| candidates.any? { |candidate| run.include?(candidate) } }
  end

  def digit_runs
    @digit_runs ||= text.scan(DIGIT_RUN).map { |run| run.delete('^0-9') }
  end

  def name?(name)
    wanted = words(name).select { |word| word.length >= NAME_WORD_MIN_CHARS }
    wanted.any? && (wanted - known_words).empty?
  end

  def known_words
    @known_words ||= words(text) | words(@profile_name)
  end

  def words(text)
    I18n.transliterate(text).downcase.scan(/[a-z]+/)
  end
end
