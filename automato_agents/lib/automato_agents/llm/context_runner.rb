# Agents::Runner (ai-agents 0.14.0) builds every chat, the first one and the one after each
# handoff, from the global RubyLLM configuration, which has no OpenRouter key. This runner
# builds them from the given RubyLLM context instead, so each request carries the account key
# and time budget. With a guard (Agents::RoundGuard), the chat calls it before each tool call and
# each request, and an error it raises ends the run. Once a run used up its turns or its time for
# tool rounds, #final_answer asks the model, on the same chat, for one more response with no tool
# call allowed.
# spec/automato_agents/lib/automato_agents/llm/context_runner_spec.rb pins the ai-agents internals it relies on.
class AutomatoAgents::Llm::ContextRunner < Agents::Runner
  # The result of a tool call of the last response that did not run, as the guard stopped the run
  # before it: the API refuses a tool call without a result.
  SKIPPED_TOOL_RESULT = 'não executada: limite de tempo do turno'.freeze
  # Asks for the answer after the tool calls, so the model tells the customer only what was done.
  FINAL_ANSWER_REMINDER = 'Responda agora ao cliente com o JSON, com base no que já foi feito. ' \
                          'Só diga que passou a conversa para a equipe se marcar a passagem.'.freeze

  def initialize(llm_context, guard: nil)
    super()
    @llm_context = llm_context
    @guard = guard
  end

  # One more request on the chat of the last run (its history, tool calls and results included),
  # where no tool may be called (tool_choice none; RubyLLM's OpenRouter provider then leaves the
  # tools out of the request), so the model answers with the response format of the agent. The
  # tool calls of the last response that did not run get SKIPPED_TOOL_RESULT first, then a user
  # message asks for the answer (FINAL_ANSWER_REMINDER).
  # Returns the RubyLLM::Message of the response.
  def final_answer
    answer_skipped_tool_calls
    follow_up(FINAL_ANSWER_REMINDER)
  end

  # One more request on the chat of the last run, after a user message, where no tool may be
  # called (Agents::Execution: the final answer, or the correction of an answer). Returns the
  # RubyLLM::Message of the response.
  def follow_up(message)
    @chat.add_message(role: :user, content: message)
    @chat.with_tool_options(choice: :none) if @chat.tools.any?
    @chat.generate
  end

  private

  def answer_skipped_tool_calls
    response = @chat.messages.reverse.find { |message| message.role == :assistant }
    return unless response&.tool_call?

    answered = @chat.messages.filter_map { |message| message.tool_call_id if message.tool_result? }
    response.tool_calls.except(*answered).each_key do |tool_call_id|
      @chat.add_message(role: :tool, content: SKIPPED_TOOL_RESULT, tool_call_id: tool_call_id)
    end
  end

  def build_chat(agent)
    chat = @llm_context.chat(
      model: agent.model,
      provider: agent.provider,
      protocol: agent.protocol,
      assume_model_exists: agent.assume_model_exists
    )
    guard_chat(chat) if @guard
    @chat = chat
  end

  # RubyLLM runs these hooks without rescuing their errors: before_tool_call for any tool name
  # the model used (the guard records one the chat does not have), before_request once a request
  # is rendered, before it is sent.
  def guard_chat(chat)
    chat.before_tool_call { |tool_call| @guard.before_tool_call!(chat.tools.key?(tool_call.name.to_sym) ? nil : tool_call) }
    chat.before_request { |_payload| @guard.before_request! }
  end
end
