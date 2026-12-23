# The value the model gives for a field of a form procedure (AutomatoAgents::ProcedureField),
# checked in code by the field type and normalized to the value stored:
# - email: the Devise format (the one of Contact) with a dot in the domain, in lowercase;
# - phone: a Brazilian number, with the area code (DDD, no zero) and 8 (landline) or 9 (mobile,
#   starting with 9) digits, with or without +55 and punctuation; stored as +55DDDNUMBER;
# - cpf: 11 digits whose two check digits match (punctuation allowed), not all the same digit;
#   stored as 000.000.000-00;
# - text: one line of up to the field max_chars; a longer one is cut there (ending in an ellipsis)
#   and kept, marked truncated, so the customer is not asked again for a long message;
# - choice: one of the options, by its value or its label (case and accents ignored); stored as
#   the option value.
class AutomatoAgents::Procedures::FieldValue
  # truncated: a text value cut at the field max_chars.
  Result = Struct.new(:value, :error, :truncated, keyword_init: true) do
    def valid?
      error.nil?
    end
  end

  # The check of each type.
  CHECKS = { 'email' => :email, 'phone' => :phone, 'cpf' => :cpf, 'text' => :short_text, 'choice' => :choice }.freeze
  EMAIL_MAX_CHARS = 254
  # Only digits and the usual phone punctuation.
  PHONE_CHARS = /\A[\d\s()+\-.]+\z/
  CPF_CHARS = /\A[\d\s.\-]+\z/
  TRUNCATION_MARK = '…'.freeze

  def initialize(field)
    @field = field
  end

  # raw: the argument of the model, a string or another JSON scalar.
  def check(raw)
    given = [String, Numeric].any? { |kind| raw.is_a?(kind) } ? raw.to_s.strip : ''
    return invalid('veio vazio') if given.empty?

    send(CHECKS.fetch(@field.type), given)
  end

  # What a value of the field looks like, in pt-BR for the model.
  def format_hint
    case @field.type
    when 'email' then 'um endereço de e-mail (ex.: nome@exemplo.com)'
    when 'phone' then 'um telefone brasileiro com DDD (ex.: 11 98765-4321)'
    when 'cpf' then 'um CPF com 11 dígitos (ex.: 123.456.789-09)'
    when 'text' then "um texto de até #{@field.max_chars} caracteres, com as palavras do cliente"
    when 'choice' then "uma destas opções, pelo valor: #{options_list}"
    end
  end

  private

  def email(text)
    value = text.downcase
    valid_format = value.length <= EMAIL_MAX_CHARS && value.match?(Devise.email_regexp) && value.split('@').last.include?('.')
    return invalid('não é um endereço de e-mail válido') unless valid_format

    valid(value)
  end

  def phone(text)
    return invalid('não é um telefone') unless text.match?(PHONE_CHARS)

    digits = text.delete('^0-9')
    digits = digits.delete_prefix('55') if digits.length.in?([12, 13]) && digits.start_with?('55')
    return invalid('não é um telefone brasileiro válido (DDD e número)') unless brazilian_phone?(digits)

    valid("+55#{digits}")
  end

  # The area code has no zero; a mobile number has 9 digits starting with 9, a landline 8 starting with 2 to 5.
  def brazilian_phone?(digits)
    return false unless digits.match?(/\A[1-9]{2}\d+\z/)

    case digits.length
    when 11 then digits[2] == '9'
    when 10 then digits[2].in?(%w[2 3 4 5])
    else false
    end
  end

  def cpf(text)
    digits = text.delete('^0-9')
    return invalid('não é um CPF (precisa ter 11 dígitos)') unless text.match?(CPF_CHARS) && digits.length == 11
    return invalid('não é um CPF válido (os dígitos verificadores não conferem)') unless cpf_check_digits?(digits)

    valid("#{digits[0, 3]}.#{digits[3, 3]}.#{digits[6, 3]}-#{digits[9, 2]}")
  end

  def cpf_check_digits?(digits)
    return false if digits.chars.uniq.size == 1

    numbers = digits.chars.map(&:to_i)
    cpf_digit(numbers.first(9)) == numbers[9] && cpf_digit(numbers.first(10)) == numbers[10]
  end

  # The check digit of the first 9 (or 10) digits: weights from 10 (or 11) down to 2, mod 11.
  def cpf_digit(numbers)
    sum = numbers.each_with_index.sum { |number, index| number * (numbers.length + 1 - index) }
    remainder = sum % 11
    remainder < 2 ? 0 : 11 - remainder
  end

  def short_text(text)
    value = text.squish
    return valid(value) if value.length <= @field.max_chars

    Result.new(value: value.truncate(@field.max_chars, omission: TRUNCATION_MARK), truncated: true)
  end

  def choice(text)
    wanted = comparable(text)
    option = @field.options.find { |candidate| comparable(candidate.value) == wanted || comparable(candidate.label) == wanted }
    return invalid("não é uma das opções (#{options_list})") unless option

    valid(option.value)
  end

  def comparable(text)
    I18n.transliterate(text.to_s.squish).downcase
  end

  def options_list
    @field.options.map { |option| "#{option.value} (#{AutomatoAgents::Tools::AccountText.clean(option.label, 100)})" }.join(', ')
  end

  def valid(value)
    Result.new(value: value)
  end

  def invalid(reason)
    Result.new(error: reason)
  end
end
