# Every required field of the form procedure of the turn is done (Procedures::Progress#completing?):
# Agents::RoundGuard raises it before the next request to the model, which is not needed, since the
# code completes the turn (Procedures::Completion and the procedure handoff). Agents::Execution
# takes it as the end of the run, not as a failure.
class AutomatoAgents::Agents::ProcedureCompletedSignal < StandardError
end
