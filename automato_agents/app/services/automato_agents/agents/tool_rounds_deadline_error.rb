# A turn with tools reached Agents::Execution::TOOL_ROUNDS_DEADLINE (Agents::RoundGuard): no tool
# call runs and no other request to the model starts, so the turn takes its failure path instead
# of outlasting the conversation lock.
class AutomatoAgents::Agents::ToolRoundsDeadlineError < StandardError
end
