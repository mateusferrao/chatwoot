# What the customer wrote in the conversation a turn sees: the customer messages of its history
# and the ones it answers (as text, the media turned into it included), the summary of the older
# ones, and the name of the contact profile. A tool that writes a value the customer gives (an
# e-mail, a phone number, a CPF, a name) takes it only if the customer wrote it, so the model
# cannot write one it made up (Tools::UpdateContact, Tools::RecordField):
# - an e-mail: in the text, case and accents ignored;
# - a phone number or a CPF: its digits in a run of digits of the text (spaces, dots, dashes,
#   parentheses and "+" between them ignored), with or without the country code 55; one without
#   digits ("não sei") as a text, like an e-mail, so its check can refuse it;
# - a name: each word of three letters or more in the text or in the profile name (case and
#   accents ignored).
# Built once per turn from what the turn already read, with no query.
class AutomatoAgents::Tools::CustomerText
  NAME_WORD_MIN_CHARS = 3
  # A run of digits with the usual separators of a phone number or a CPF between them.
  DIGIT_RUN = /\d[\d\s().+-]*\d|\d/

  # texts: the customer texts (nil ones are left out). profile_name: of the contact, if any.
  def initialize(texts, profile_name: nil)
    @text = texts.compact.join("\n")
    @profile_name = profile_name.to_s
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

  def written?(value)
    wanted = comparable(value)
    wanted.present? && comparable_text.include?(wanted)
  end

  def comparable_text
    @comparable_text ||= comparable(@text)
  end

  def comparable(text)
    I18n.transliterate(text.squish).downcase
  end

  def digits?(digits)
    candidates = [digits, digits.delete_prefix('55')].uniq
    digit_runs.any? { |run| candidates.any? { |candidate| run.include?(candidate) } }
  end

  def digit_runs
    @digit_runs ||= @text.scan(DIGIT_RUN).map { |run| run.delete('^0-9') }
  end

  def name?(name)
    wanted = words(name).select { |word| word.length >= NAME_WORD_MIN_CHARS }
    wanted.any? && (wanted - known_words).empty?
  end

  def known_words
    @known_words ||= words(@text) | words(@profile_name)
  end

  def words(text)
    I18n.transliterate(text).downcase.scan(/[a-z]+/)
  end
end
