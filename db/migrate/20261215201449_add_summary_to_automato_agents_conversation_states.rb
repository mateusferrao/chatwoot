class AddSummaryToAutomatoAgentsConversationStates < ActiveRecord::Migration[8.0]
  def change
    add_column :automato_agents_conversation_states, :summary, :text
    add_column :automato_agents_conversation_states, :summarized_through_message_id, :bigint
  end
end
