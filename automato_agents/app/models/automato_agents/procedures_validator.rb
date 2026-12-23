# Checks the form procedures of an AgentVersion (AgentVersion#procedures, typed as JSON in the
# Super Admin), with messages that say where the problem is:
# - text that is not JSON (kept as posted by AutomatoAgents::ProceduresField);
# - the shape (Procedure::SCHEMA), one message per problem with its path, e.g. "[0].fields[1].type";
# - the fields: unique keys, not the reserved note variables, at least one required, options only
#   (and always) in choice fields, unique option values;
# - on_complete: the fields and options it names exist (a choice field where options are named),
#   the e-mail field is an email field, the labels and custom attributes exist in the account (an
#   attribute key the account has for both the conversation and the contact is refused, as the
#   procedure names it by its key), the note template only uses known variables, the handoff
#   message is not blank and its destination is assignable (AgentVersion#handoff_destination_assignable?).
class AutomatoAgents::ProceduresValidator
  # The shape problems shown, at most.
  MAX_SHAPE_ERRORS = 10
  JSON_TYPES = %w[string integer number boolean object array null].freeze

  def self.validate(version)
    new(version).validate
  end

  def initialize(version)
    @version = version
    @data = version.procedures
  end

  def validate
    return add_error(:invalid_json) if @data.is_a?(String)
    return unless valid_shape?

    @data.each { |data| validate_procedure(AutomatoAgents::Procedure.new(data)) }
  end

  private

  # Adds the shape errors; true when there is none.
  def valid_shape?
    errors = AutomatoAgents::Procedure.schemer.validate(@data).first(MAX_SHAPE_ERRORS)
    errors.each { |error| add_error(:shape, path: path(error['data_pointer']), problem: problem(error)) }
    errors.empty?
  end

  # "/0/fields/1/type" as "[0].fields[1].type".
  def path(pointer)
    segments = pointer.to_s.split('/').drop(1)
    return I18n.t('automato_agents.procedures.root') if segments.empty?

    segments.map { |segment| segment.match?(/\A\d+\z/) ? "[#{segment}]" : ".#{segment}" }.join.delete_prefix('.')
  end

  def problem(error)
    keyword = error['type']
    scope = 'automato_agents.procedures.problems'
    schema = error['schema'].is_a?(Hash) ? error['schema'] : {}
    case keyword
    when 'required' then I18n.t("#{scope}.required", keys: error.dig('details', 'missing_keys').to_a.join(', '))
    when 'enum' then I18n.t("#{scope}.enum", values: schema['enum'].to_a.join(', '))
    when 'minLength', 'maxLength', 'minItems', 'maxItems', 'minimum', 'maximum' then I18n.t("#{scope}.#{keyword}", limit: schema[keyword])
    when 'schema', 'pattern', 'uniqueItems', 'type' then I18n.t("#{scope}.#{keyword}")
    when *JSON_TYPES then I18n.t("#{scope}.json_type", type: keyword)
    else I18n.t("#{scope}.other", keyword: keyword)
    end
  end

  def validate_procedure(procedure)
    validate_fields(procedure)
    validate_choices(procedure, 'labels_by_option', procedure.labels_by_option)
    validate_choices(procedure, 'priority_by_option', procedure.priority_by_option)
    validate_contact_email(procedure)
    validate_attribute_fields(procedure)
    validate_note_template(procedure)
    validate_handoff(procedure)
    return if account.nil?

    validate_labels(procedure)
    validate_attributes(procedure)
  end

  def validate_fields(procedure)
    keys = procedure.fields.map(&:key)
    repeated = keys.select { |key| keys.count(key) > 1 }.uniq
    add_error(:duplicate_fields, keys: repeated.join(', ')) if repeated.any?
    reserved = keys & AutomatoAgents::Procedures::NoteTemplate::RESERVED
    add_error(:reserved_fields, keys: reserved.join(', ')) if reserved.any?
    add_error(:no_required_field) if procedure.required_fields.empty?
    procedure.fields.each { |field| validate_options(field) }
  end

  def validate_options(field)
    return add_error(:options_not_choice, field: field.key) if !field.choice? && field.options.any?
    return add_error(:options_missing, field: field.key) if field.choice? && field.options.empty?

    validate_unique_options(field)
  end

  def validate_unique_options(field)
    values = field.options.map(&:value)
    repeated = values.select { |value| values.count(value) > 1 }.uniq
    add_error(:duplicate_options, field: field.key, values: repeated.join(', ')) if repeated.any?
  end

  # by_option: { field key => { option value => ... } }
  def validate_choices(procedure, section, by_option)
    by_option.each do |key, values|
      field = procedure.field(key)
      next add_error(:unknown_field, section: section, field: key) if field.nil?
      next add_error(:not_choice_field, section: section, field: key) unless field.choice?

      unknown = values.keys - field.options.map(&:value)
      add_error(:unknown_options, section: section, field: key, values: unknown.join(', ')) if unknown.any?
    end
  end

  def validate_contact_email(procedure)
    key = procedure.contact_email_field
    return if key.nil?

    field = procedure.field(key)
    return add_error(:unknown_field, section: 'contact_email_field', field: key) if field.nil?

    add_error(:contact_email_not_email, field: key) unless field.type == 'email'
  end

  def validate_note_template(procedure)
    unknown = AutomatoAgents::Procedures::NoteTemplate.variables(procedure.note_template).reject do |name, label|
      known_variable?(procedure, name, label)
    end
    add_error(:unknown_variables, variables: unknown.map { |name, label| label ? "#{name}.label" : name }.uniq.join(', ')) if unknown.any?
  end

  # A field, a reserved variable, or the label of a choice field.
  def known_variable?(procedure, name, label)
    field = procedure.field(name)
    return field&.choice? if label

    field.present? || AutomatoAgents::Procedures::NoteTemplate::RESERVED.include?(name)
  end

  def validate_handoff(procedure)
    add_error(:handoff_message_blank) if procedure.handoff_message.strip.empty?
    destination = procedure.handoff_destination
    add_error(:"#{destination['type']}_destination_not_assignable") unless @version.handoff_destination_assignable?(destination)
  end

  def validate_labels(procedure)
    labels = procedure.labels_by_option.values.flat_map { |values| values.values.compact }.uniq
    missing = labels - account.labels.where(title: labels).pluck(:title)
    add_error(:labels_not_found, labels: missing.join(', ')) if missing.any?
  end

  def validate_attribute_fields(procedure)
    procedure.attributes.each_key do |key|
      add_error(:unknown_field, section: 'attributes', field: key) if procedure.field(key).nil?
    end
  end

  def validate_attributes(procedure)
    keys = procedure.attributes.values.uniq
    models = account.custom_attribute_definitions.where(attribute_key: keys).pluck(:attribute_key, :attribute_model)
    missing = keys - models.map(&:first)
    add_error(:attributes_not_found, attributes: missing.join(', ')) if missing.any?
    ambiguous = models.map(&:first).tally.select { |_key, count| count > 1 }.keys
    add_error(:attributes_ambiguous, attributes: ambiguous.join(', ')) if ambiguous.any?
  end

  def add_error(type, **)
    @version.errors.add(:procedures, type, **)
  end

  def account
    @version.account
  end
end
