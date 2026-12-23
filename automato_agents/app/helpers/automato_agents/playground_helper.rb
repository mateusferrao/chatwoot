# What the playground session page shows of each turn, read from its run and steps: the knowledge
# base chunks used, the tool calls (simulated), the models called, the duration and the simulated
# handoff; and the progress of the form procedure of the session.
module AutomatoAgents::PlaygroundHelper
  # The session page reloads itself this often while the agent is answering.
  REFRESH_SECONDS = 3

  # The agent message that closes each run of the messages (a reply may be split in several), under
  # which the page shows the turn details.
  def playground_last_replies(messages)
    messages.select(&:run_id).group_by(&:run_id).values.to_set(&:last)
  end

  # Each chunk of the knowledge_search steps of the run, as recorded (source_title, score...).
  def playground_chunks(run)
    run.steps.select { |step| step.kind == 'knowledge_search' }.flat_map { |step| step.output['chunks'] }
  end

  # A chunk as the playground shows it: its source, its position and its cosine similarity to the
  # customer text (the fused score only ranks the chunks of one search); chunks found only by
  # their words have no similarity.
  def playground_chunk_label(chunk)
    scope = 'automato_agents.super_admin.playground_sessions'
    attributes = { title: chunk['source_title'], position: chunk['position'] }
    return t("#{scope}.chunk_by_words", **attributes) if chunk['similarity'].nil?

    t("#{scope}.chunk", **attributes, similarity: chunk['similarity'].to_f.round(2))
  end

  # One line for each tool call of the run (simulated in the playground), in order.
  def playground_tool_calls(run)
    run.steps.select { |step| step.kind == 'tool_call' }.map { |step| AutomatoAgents::RunStepsField.tool_call_summary(step) }
  end

  def playground_models(run)
    run.steps.select { |step| step.kind == 'llm_call' }.map(&:name).uniq
  end

  def playground_duration_ms(run)
    ((run.finished_at - run.started_at) * 1000).round if run.started_at && run.finished_at
  end

  # The handoff step of the session runs, nil while no turn handed it off.
  def playground_handoff_step(playground_session)
    AutomatoAgents::Step.where(run: playground_session.runs, kind: 'handoff').order(:id).last
  end

  def playground_destination_name(destination, account)
    AutomatoAgents::HandoffRulesField.destination_name(destination, account)
  end

  # The progress of the form procedure of the session version, nil without one: its status and a
  # line per field, with the value (or not informed, or the invalid attempts while pending).
  def playground_procedure(playground_session)
    procedure = AutomatoAgents::Procedure.of(playground_session.agent_version)
    return if procedure.nil?

    scope = 'automato_agents.super_admin.playground_sessions'
    progress = AutomatoAgents::Procedures::Progress.new(procedure, playground_session)
    status = if progress.completed?
               'completed'
             elsif progress.started?
               'active'
             else
               'not_started'
             end
    fields = procedure.fields.map { |field| "#{field.label}: #{playground_field_value(progress, field, scope)}" }
    { name: procedure.name, status: t("#{scope}.procedure_statuses.#{status}"), fields: fields }
  end

  def playground_field_value(progress, field, scope)
    return progress.value(field) if progress.valid?(field)
    return t("#{scope}.field_not_informed") if progress.done?(field)

    t("#{scope}.field_pending", attempts: progress.attempts(field), max_attempts: field.max_attempts)
  end

  # The text the media port got from the attachment, nil while it has none.
  def playground_attachment_text(attachment)
    AutomatoAgents::Media::Kind.stored_text(attachment)
  end
end
