class AddProceduresToAutomatoAgents < ActiveRecord::Migration[8.0]
  def change
    # The form procedures of the version (AutomatoAgents::Procedure); they travel with the version.
    add_column :automato_agents_agent_versions, :procedures, :jsonb, null: false, default: []
    # The progress of the procedure in the conversation, and in the playground session (AutomatoAgents::Procedures::Progress).
    add_column :automato_agents_conversation_states, :procedure_state, :jsonb, null: false, default: {}
    add_column :automato_agents_playground_sessions, :procedure_state, :jsonb, null: false, default: {}
  end
end
