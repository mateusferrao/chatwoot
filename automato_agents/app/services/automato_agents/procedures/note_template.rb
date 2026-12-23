# The private note of a completed procedure (Procedure#note_template), with its variables filled:
# - {{campo}}: the value of the field (the option value of a choice field);
# - {{campo.label}}: the label of the option chosen in a choice field;
# - {{nome}}: the name of the contact;
# - {{primeiro_contato}}: when the conversation (or the playground session) started, in São Paulo
#   time, as dd/mm/aaaa HH:MM.
# A field without a valid value (not informed, or optional and not given) and a contact without a
# name read as Procedure#not_informed_text.
class AutomatoAgents::Procedures::NoteTemplate
  VARIABLE = /\{\{\s*([a-z][a-z0-9_]*)(\.label)?\s*\}\}/
  CONTACT_NAME = 'nome'.freeze
  FIRST_CONTACT = 'primeiro_contato'.freeze
  RESERVED = [CONTACT_NAME, FIRST_CONTACT].freeze
  TIME_ZONE = 'America/Sao_Paulo'.freeze
  TIME_FORMAT = '%d/%m/%Y %H:%M'.freeze

  # The variables of a template, as [name, label?] pairs: e.g. [["motivo", true], ["nome", false]].
  def self.variables(template)
    template.to_s.scan(VARIABLE).map { |name, label| [name, label.present?] }
  end

  # progress: the Procedures::Progress of the procedure; contact_name may be nil.
  def initialize(progress, contact_name:, first_contact_at:)
    @progress = progress
    @procedure = progress.procedure
    @contact_name = contact_name
    @first_contact_at = first_contact_at
  end

  def render
    @procedure.note_template.to_s.gsub(VARIABLE) do |variable|
      replacement(Regexp.last_match(1), Regexp.last_match(2).present?) || variable
    end
  end

  private

  def replacement(name, label)
    return @contact_name.presence || @procedure.not_informed_text if name == CONTACT_NAME
    return @first_contact_at.in_time_zone(TIME_ZONE).strftime(TIME_FORMAT) if name == FIRST_CONTACT

    field_value(@procedure.field(name), label) if @procedure.field(name)
  end

  def field_value(field, label)
    value = @progress.value(field)
    return @procedure.not_informed_text if value.nil?

    label ? field.option(value)&.label : value
  end
end
