# The model is in a loop of tool calls that do nothing new (Agents::RoundGuard: two responses in a
# row, or a call repeated after it did nothing in the turn): the guard raises it before the next
# request, as more rounds would only repeat the calls, and Agents::Execution asks for the final
# answer, with no tool call allowed.
class AutomatoAgents::Agents::NoProgressSignal < StandardError
end
