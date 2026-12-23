# The actions of a procedure completed in a turn (Procedure on_complete), done by the code, never
# chosen by the model, through the same tools the agent calls (AutomatoAgents::Tools), each with a
# configuration of its own holding only the value the procedure gives it. So each action is
# checked, done as the team bot, skipped once a person took over (Run#still_served?), simulated in
# the playground and recorded as a tool_call step (marked procedure: true) like a call of the model:
# - a label for each option chosen that has one (labels_by_option);
# - the private note from the template (Procedures::NoteTemplate), cut at the note limit;
# - the highest priority of the options chosen (priority_by_option);
# - the valid e-mail of contact_email_field on the contact (never merging contacts);
# - each valid field in its custom attribute (attributes), the label of the option for a choice.
# Fields not informed apply nothing. The handoff with the procedure message and destination is the
# caller's (Handoff#deliver_procedure, or the simulated one of the playground).
class AutomatoAgents::Procedures::Completion
  def initialize(run:, progress:)
    @run = run
    @progress = progress
    @procedure = progress.procedure
    @conversation = run.conversation
  end

  def apply!
    labels.each { |label| call(AutomatoAgents::Tools::AddLabel, { 'add_label' => { 'labels' => [label] } }, etiqueta: label) }
    call(AutomatoAgents::Tools::PrivateNote, {}, nota: note) if @procedure.note_template
    call(AutomatoAgents::Tools::SetPriority, { 'set_priority' => { 'priorities' => [priority] } }, prioridade: priority) if priority
    write_contact_email
    attribute_values.each { |key, value| write_attribute(key, value) }
  end

  private

  # ai-agents calls a tool with its context first; none is needed here.
  def call(tool, config, **arguments)
    tool.new(run: @run, conversation: @conversation, simulated: @conversation.nil?, config: AutomatoAgents::AgentTools.new(config),
             by_procedure: true)
        .perform(nil, **arguments)
  end

  def chosen_options(by_option)
    by_option.filter_map do |key, values|
      field = @procedure.field(key)
      value = field && @progress.value(field)
      values.to_h[value] if value
    end
  end

  def labels
    chosen_options(@procedure.labels_by_option).compact.uniq
  end

  def priority
    priorities = chosen_options(@procedure.priority_by_option)
    AutomatoAgents::AgentTools::PRIORITIES.reverse.find { |candidate| priorities.include?(candidate) }
  end

  def note
    contact_name = @conversation ? @conversation.contact&.name : AutomatoAgents::Playground::Turn::CONTACT_NAME
    first_contact_at = (@conversation || @run.playground_session).created_at
    AutomatoAgents::Procedures::NoteTemplate.new(@progress, contact_name: contact_name, first_contact_at: first_contact_at)
                                            .render.truncate(AutomatoAgents::Tools::PrivateNote::MAX_CHARS)
  end

  def write_contact_email
    field = @procedure.contact_email_field && @procedure.field(@procedure.contact_email_field)
    email = field && @progress.value(field)
    return if email.nil?

    call(AutomatoAgents::Tools::UpdateContact, { 'update_contact' => { 'fields' => ['email'] } }, campo: 'email', valor: email)
  end

  # { attribute key => value } of the valid fields: the option label of a choice field.
  def attribute_values
    @procedure.attributes.filter_map do |key, attribute_key|
      field = @procedure.field(key)
      value = field && @progress.value(field)
      [attribute_key, field.choice? ? field.option(value).label : value] if value
    end
  end

  # A key the account defines for the contact goes to the contact; any other one is tried on the
  # conversation (a definition deleted since the version was saved is refused by the tool).
  def write_attribute(key, value)
    contact = @run.account.custom_attribute_definitions.exists?(attribute_model: 'contact_attribute', attribute_key: key)
    list = contact ? 'contact_attributes' : 'conversation_attributes'
    call(AutomatoAgents::Tools::SetAttribute, { 'set_attribute' => { list => [key] } }, atributo: key, valor: value)
  end
end
