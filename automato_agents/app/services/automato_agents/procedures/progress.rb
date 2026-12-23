# The progress of the form procedure of a version (AutomatoAgents::Procedure) in a conversation
# (ConversationState#procedure_state) or in a playground session (PlaygroundSession#procedure_state),
# shared by the pieces of one turn: the agent instructions (Agents::Builder), the tool that records
# the fields (Tools::RecordField), the round guard (Agents::RoundGuard) and the completion
# (Procedures::Completion).
#
# The procedure starts when the agent records its first field (the start of the procedure only
# guides the model, which asks the first question), and completes once every required field is
# valid or not informed. A field the model gives an invalid value for counts an attempt; at
# max_attempts it is not informed and the procedure goes on. Stored state:
#   { "key" => procedure key, "status" => "active" | "completed", "started_at", "completed_at",
#     "fields" => { field key => { "status" => "valid" | "not_informed" (absent while pending),
#                                  "value" => normalized value (valid only), "attempts" => invalid attempts } } }
# The progress of another procedure (the version changed its key) is ignored and replaced.
#
# Concurrency: a turn runs under the lock of its conversation (TurnJob) or session
# (Playground::TurnJob), and its tool calls run one after the other, so one progress at a time
# writes the state.
class AutomatoAgents::Procedures::Progress
  # status: valid, retry (invalid, attempts left), not_informed, unknown_field, already_recorded
  # or procedure_completed (the procedure was completed before the call).
  Outcome = Struct.new(:status, :field, :attempts, :reason, keyword_init: true)

  # The value the model records for a field the customer does not know or does not want to give.
  NOT_INFORMED_VALUE = 'nao_informado'.freeze
  DONE_STATUSES = %w[valid not_informed].freeze

  attr_reader :procedure

  # The progress of the procedure of the version in the store, nil when the version has none or
  # the procedure is already completed there.
  def self.open_for(version, store)
    procedure = AutomatoAgents::Procedure.of(version)
    return if procedure.nil?

    progress = new(procedure, store)
    progress unless progress.completed?
  end

  # store: the ConversationState or the PlaygroundSession that keeps the procedure_state.
  def initialize(procedure, store)
    @procedure = procedure
    @store = store
    stored = store.procedure_state.to_h
    @state = stored['key'] == procedure.key ? stored.deep_dup : {}
  end

  def started?
    @state['status'].present?
  end

  def completed?
    @state['status'] == 'completed'
  end

  # The procedure was completed by a field recorded in this turn: the code completes the turn.
  def completed_in_turn?
    @completed_in_turn == true
  end

  # Checks the value of the model for a field and keeps the state. raw: the argument of the model.
  def record(key, raw)
    field = @procedure.field(key)
    return Outcome.new(status: 'unknown_field') if field.nil?
    return Outcome.new(status: 'procedure_completed', field: field) if completed?
    return Outcome.new(status: 'already_recorded', field: field) if done?(field)

    outcome = check(field, raw)
    save
    outcome
  end

  def done?(field)
    DONE_STATUSES.include?(field_state(field.key)['status'])
  end

  def valid?(field)
    field_state(field.key)['status'] == 'valid'
  end

  # The normalized value of a valid field, nil otherwise.
  def value(field)
    field_state(field.key)['value'] if valid?(field)
  end

  def attempts(field)
    field_state(field.key)['attempts'].to_i
  end

  def valid_fields
    @procedure.fields.select { |field| valid?(field) }
  end

  def not_informed_fields
    @procedure.fields.select { |field| field_state(field.key)['status'] == 'not_informed' }
  end

  # The fields still to be given, in the order of the procedure.
  def pending_fields
    @procedure.fields.reject { |field| done?(field) }
  end

  # The required field to ask next, nil once they are all done.
  def next_field
    pending_fields.find(&:required?)
  end

  private

  def check(field, raw)
    entry = field_state(field.key)
    if raw.to_s.strip.casecmp?(NOT_INFORMED_VALUE)
      outcome = Outcome.new(status: 'not_informed', field: field, attempts: entry['attempts'].to_i)
      return finish(field, entry.merge('status' => 'not_informed'), outcome)
    end

    result = AutomatoAgents::Procedures::FieldValue.new(field).check(raw)
    return finish(field, entry.merge('status' => 'valid', 'value' => result.value), Outcome.new(status: 'valid', field: field)) if result.valid?

    invalid_attempt(field, entry, result.error)
  end

  # One more invalid attempt: the field is not informed once they reach max_attempts.
  def invalid_attempt(field, entry, reason)
    attempts = entry['attempts'].to_i + 1
    exhausted = attempts >= field.max_attempts
    entry = entry.merge('attempts' => attempts)
    entry['status'] = 'not_informed' if exhausted
    finish(field, entry, Outcome.new(status: exhausted ? 'not_informed' : 'retry', field: field, attempts: attempts, reason: reason))
  end

  def finish(field, entry, outcome)
    fields = @state['fields'].to_h.merge(field.key => entry)
    @state = { 'key' => @procedure.key, 'status' => 'active', 'started_at' => @state['started_at'] || Time.current.iso8601, 'fields' => fields }
    complete if @procedure.required_fields.all? { |required| done?(required) }
    outcome
  end

  def complete
    @state = @state.merge('status' => 'completed', 'completed_at' => Time.current.iso8601)
    @completed_in_turn = true
  end

  def save
    @store.update!(procedure_state: @state)
  end

  def field_state(key)
    @state['fields'].to_h.fetch(key, {})
  end
end
