# Runs the agent of a turn once (one provider request: the agent has no tools) and records each
# model call: the usage in the ledger, with the team, the conversation (none in the playground)
# and the run, and an llm_call step. Shared by the conversation turn (AutomatoAgents::Turn) and the
# playground turn (AutomatoAgents::Playground::Turn).
class AutomatoAgents::Agents::Execution
  # The agent has no tools, so one provider request answers it (see the time budget in
  # AutomatoAgents::Llm::OpenRouterProvider).
  MAX_TURNS = 1

  def initialize(run:, llm_context:)
    @run = run
    @llm_context = llm_context
  end

  # input: the text of the customer messages the turn answers; history_entries: the
  # conversation_history before them. Returns the agent output (the JSON of Agents::Reply), once
  # its calls are recorded; raises the error of the run, or Turn::BlankTextError without output.
  def output(agent, input, history_entries)
    llm_calls = []
    started_at = Time.current
    result = run_agent(agent, input, history_entries, llm_calls)
    record_llm_calls(input, llm_calls, started_at)
    raise result.error if result.error
    raise AutomatoAgents::Turn::BlankTextError, 'the agent returned no text' if result.output.blank?

    result.output
  end

  private

  # The callback only collects in memory: ai-agents swallows callback exceptions, so the usage
  # is persisted afterwards, where a failure reaches the fallback path.
  def run_agent(agent, input, history_entries, llm_calls)
    collect_llm_call = proc do |_agent_name, called_model, response|
      llm_calls << { model: called_model, response: response, finished_at: Time.current }
    end

    AutomatoAgents::Llm::ContextRunner.new(@llm_context).run(
      agent, input,
      context: { conversation_history: history_entries },
      registry: { agent.name => agent },
      max_turns: MAX_TURNS,
      callbacks: { llm_call_complete: [collect_llm_call] }
    )
  end

  def record_llm_calls(input, llm_calls, started_at)
    previous_finish = started_at
    llm_calls.each do |call|
      record_llm_call(input, call, previous_finish)
      previous_finish = call[:finished_at]
    end
  end

  def record_llm_call(input, call, previous_finish)
    response = call[:response]
    entry = AutomatoAgents::Usage::Recorder.record!(
      account: @run.account, model: call[:model], message: response, team: @run.team, conversation: @run.conversation, run: @run
    )
    @run.add_step!(
      kind: 'llm_call',
      name: call[:model],
      input: { text: input },
      output: { content: response.content, input_tokens: entry.input_tokens, output_tokens: entry.output_tokens },
      cost_usd: entry.cost_usd,
      duration_ms: ((call[:finished_at] - previous_finish) * 1000).round
    )
  end
end
