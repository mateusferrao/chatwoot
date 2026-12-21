class AddHandoffToAutomatoAgents < ActiveRecord::Migration[8.0]
  def change
    # The human handoff rules of the agent version (AutomatoAgents::HandoffRules); they travel with the version.
    add_column :automato_agents_agent_versions, :handoff_rules, :jsonb, null: false, default: {}
    # How many times the agent did not know the answer since the conversation last came to it.
    add_column :automato_agents_conversation_states, :unknown_answers_count, :integer, null: false, default: 0
  end
end
