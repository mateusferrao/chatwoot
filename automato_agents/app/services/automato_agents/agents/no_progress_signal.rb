# Every tool call of a model response did nothing new (Tools::Base::NO_PROGRESS_STATUSES, or the
# same refusal of a procedure field again): Agents::RoundGuard raises it before the next request, as
# a model that repeats calls would only use up the tool rounds, and Agents::Execution asks for the
# final answer, with no tool call allowed.
class AutomatoAgents::Agents::NoProgressSignal < StandardError
end
