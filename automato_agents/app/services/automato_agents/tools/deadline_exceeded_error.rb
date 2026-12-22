# The model called a tool after Agents::Execution::TOOL_ROUNDS_DEADLINE (AutomatoAgents::Tools::Base):
# the tool does not act and the turn takes its failure path, instead of making another request
# to the model that could outlast the conversation lock.
class AutomatoAgents::Tools::DeadlineExceededError < StandardError
end
