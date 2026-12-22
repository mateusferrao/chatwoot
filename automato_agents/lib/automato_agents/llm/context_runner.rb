# Agents::Runner (ai-agents 0.14.0) builds every chat, the first one and the one after each
# handoff, from the global RubyLLM configuration, which has no OpenRouter key. This runner
# builds them from the given RubyLLM context instead, so each request carries the account key
# and time budget. With a guard (Agents::RoundGuard), the chat calls it before each tool call and
# each request, and an error it raises ends the run. spec/automato_agents/lib/automato_agents/llm/context_runner_spec.rb
# pins the ai-agents internals it relies on.
class AutomatoAgents::Llm::ContextRunner < Agents::Runner
  def initialize(llm_context, guard: nil)
    super()
    @llm_context = llm_context
    @guard = guard
  end

  private

  def build_chat(agent)
    chat = @llm_context.chat(
      model: agent.model,
      provider: agent.provider,
      protocol: agent.protocol,
      assume_model_exists: agent.assume_model_exists
    )
    guard_chat(chat) if @guard
    chat
  end

  # RubyLLM runs these hooks without rescuing their errors: before_tool_call for any tool name
  # the model used, before_request once a request is rendered, before it is sent.
  def guard_chat(chat)
    chat.before_tool_call { |_tool_call| @guard.before_tool_call! }
    chat.before_request { |_payload| @guard.before_request! }
  end
end
