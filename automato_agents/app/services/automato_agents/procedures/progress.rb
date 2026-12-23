# The progress of the form procedure of a version (AutomatoAgents::Procedure) in a conversation
# (ConversationState#procedure_state) or in a playground session (PlaygroundSession#procedure_state),
# shared by the pieces of one turn: the agent instructions (Agents::Builder), the tool that records
# the fields (Tools::RecordField), the round guard (Agents::RoundGuard) and the completion
# (Procedures::Completion).
#
# The procedure starts when the agent records its first field (the start of the procedure only
# guides the model, which asks the first question). A field the model gives an invalid value for
# counts an attempt, and so does a field the customer says they do not know or do not have
# (NOT_INFORMED_VALUE, in any of its spellings, #not_informed_value?), at most one per field in a
# turn: another refusal of the field in the turn, whatever the value, counts nothing and is marked
# repeated, and the model is told to ask the customer. At max_attempts the field is not informed
# and the procedure goes on, so a field is only left out after max_attempts replies of the customer.
# NOT_INFORMED_VALUE is taken only once the customer was asked the field: a reply of an earlier turn
# went out with it as the next question (#next_field_asked!).
#
# Once every required field is valid or not informed the procedure is completing (#completing?):
# the fields of the same model response are still recorded (an optional one the customer gave with
# the last required one goes into the note), then the run stops before its next request and the
# code completes the turn. The state says completed only after the completion actions and the
# handoff (#complete!), so a turn that stops in between (a deploy, a failure) leaves it completing,
# and the next turn completes it, without the agent (the labels, the priority and the contact are
# not changed twice; the note may be written again, which is better than losing the handoff).
# Stored state:
#   { "key" => procedure key, "status" => "active" | "completed" (absent until started), "started_at",
#     "completed_at", "fields" => { field key => { "status" => "valid" | "not_informed" (absent while pending),
#                                   "value" => normalized value (valid only), "attempts" => attempts without a value,
#                                   "asked" => true once the customer was asked it } } }
# The progress of another procedure (the version changed its key) is ignored and replaced.
#
# Concurrency: a turn runs under the lock of its conversation (TurnJob) or session
# (Playground::TurnJob), and its tool calls run one after the other, so one progress at a time
# writes the state.
class AutomatoAgents::Procedures::Progress
  # status: valid, retry (invalid, attempts left), declined (the customer did not give it, attempts
  # left), not_informed, not_asked (NOT_INFORMED_VALUE before the customer was asked: nothing
  # recorded), unknown_field or already_recorded. truncated: a text value cut at the field
  # max_chars. repeated: a refusal of a field already refused in the turn, no attempt counted.
  Outcome = Struct.new(:status, :field, :attempts, :reason, :truncated, :repeated, keyword_init: true)

  # The value the model records for a field the customer does not know or does not want to give.
  NOT_INFORMED_VALUE = 'nao_informado'.freeze
  DONE_STATUSES = %w[valid not_informed].freeze

  attr_reader :procedure

  # Whether the model gave NOT_INFORMED_VALUE, also written with an accent or a space and in any
  # case ("Não informado"), so it is never kept as the text of a field.
  def self.not_informed_value?(raw)
    raw.is_a?(String) && I18n.transliterate(raw.squish).downcase.tr(' ', '_') == NOT_INFORMED_VALUE
  end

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
    # The keys of the fields an attempt was counted for in this turn.
    @attempted = Set.new
  end

  def started?
    @state['status'].present?
  end

  def completed?
    @state['status'] == 'completed'
  end

  # Every required field is done, and the code completes the procedure (#complete! once done).
  def completing?
    !completed? && @procedure.required_fields.all? { |field| done?(field) }
  end

  # Checks the value of the model for a field and keeps the state. raw: the argument of the model.
  def record(key, raw)
    field = @procedure.field(key)
    return Outcome.new(status: 'unknown_field') if field.nil?
    return Outcome.new(status: 'already_recorded', field: field) if done?(field)

    outcome = self.class.not_informed_value?(raw) ? not_informed(field) : check(field, raw)
    save unless outcome.status == 'not_asked' || outcome.repeated
    outcome
  end

  # The reply of the turn went out with the next field as its question: the customer was asked it.
  def next_field_asked!
    field = next_field
    return if field.nil? || asked?(field)

    fields = @state['fields'].to_h.merge(field.key => field_state(field.key).merge('asked' => true))
    @state = @state.merge('key' => @procedure.key, 'fields' => fields)
    save
  end

  # The completion actions and the handoff are done.
  def complete!
    @state = @state.merge('status' => 'completed', 'completed_at' => Time.current.iso8601)
    save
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

  def asked?(field)
    field_state(field.key)['asked'] == true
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

  # A field the customer was not asked yet is not skipped: nothing is recorded. Asked, the customer
  # not giving it counts an attempt, so they are asked once more (with the default max_attempts).
  def not_informed(field)
    return Outcome.new(status: 'not_asked', field: field) unless asked?(field)

    attempt(field, 'declined')
  end

  def check(field, raw)
    result = AutomatoAgents::Procedures::FieldValue.new(field).check(raw)
    return attempt(field, 'retry', result.error) unless result.valid?

    finish(field, 'status' => 'valid', 'value' => result.value)
    Outcome.new(status: 'valid', field: field, truncated: result.truncated)
  end

  # One more attempt without a value: the field is not informed once they reach max_attempts.
  # status: retry (an invalid value) or declined, while attempts are left. A field already refused
  # in the turn counts nothing: the customer gets the question before the next attempt.
  def attempt(field, status, reason = nil)
    return Outcome.new(status: status, field: field, attempts: attempts(field), reason: reason, repeated: true) if @attempted.include?(field.key)

    @attempted << field.key
    count = attempts(field) + 1
    exhausted = count >= field.max_attempts
    finish(field, exhausted ? { 'attempts' => count, 'status' => 'not_informed' } : { 'attempts' => count })
    Outcome.new(status: exhausted ? 'not_informed' : status, field: field, attempts: count, reason: reason)
  end

  def finish(field, changes)
    fields = @state['fields'].to_h.merge(field.key => field_state(field.key).merge(changes))
    @state = @state.merge('key' => @procedure.key, 'status' => 'active', 'started_at' => @state['started_at'] || Time.current.iso8601,
                          'fields' => fields)
  end

  def save
    @store.update!(procedure_state: @state)
  end

  def field_state(key)
    @state['fields'].to_h.fetch(key, {})
  end
end
