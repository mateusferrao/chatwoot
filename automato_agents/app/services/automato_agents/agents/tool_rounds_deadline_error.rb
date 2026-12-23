# A turn with tools reached Agents::Execution::TOOL_ROUNDS_DEADLINE (Agents::RoundGuard): no tool
# call runs and no other tool round starts. Agents::Execution then asks for the final answer while
# FINAL_ANSWER_DEADLINE allows it; past that, or past it during the final answer, the turn takes its
# failure path instead of outlasting the conversation lock.
class AutomatoAgents::Agents::ToolRoundsDeadlineError < StandardError
end
