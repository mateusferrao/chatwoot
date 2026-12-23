# The form procedure of the turn was completed by the fields the agent recorded
# (Procedures::Progress#completed_in_turn?): Agents::RoundGuard raises it before the next request
# to the model, which is not needed, since the code completes the turn (Procedures::Completion and
# the procedure handoff). Agents::Execution takes it as the end of the run, not as a failure.
class AutomatoAgents::Agents::ProcedureCompletedSignal < StandardError
end
