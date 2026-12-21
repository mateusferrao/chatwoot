class CreateAutomatoAgentsPlayground < ActiveRecord::Migration[8.0]
  # A test conversation with the agent of a team, in the Super Admin: nothing of it is created in the
  # account CRM (no inbox, contact, conversation nor message of the core).
  def change
    create_sessions
    create_messages
    create_attachments

    # A run answers either a conversation or a playground session.
    # Rollback: it fails once playground runs exist (conversation_id cannot be NOT NULL again);
    # delete them first. The index and the foreign key on automato_agents_runs are created without
    # `concurrently`, holding a write lock on the table while they are built: fine while it is small.
    change_column_null :automato_agents_runs, :conversation_id, true
    add_reference :automato_agents_runs, :playground_session,
                  foreign_key: { to_table: :automato_agents_playground_sessions, on_delete: :cascade }
  end

  private

  def create_sessions
    create_table :automato_agents_playground_sessions do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }
      t.references :team, null: false, foreign_key: { to_table: :automato_agents_teams, on_delete: :cascade }
      # nil: the default agent of a team without versions
      t.references :agent_version, foreign_key: { to_table: :automato_agents_agent_versions, on_delete: :cascade }
      # the Super Admin who opened it
      t.bigint :author_id
      t.integer :unknown_answers_count, null: false, default: 0
      # the handoff rule that would have handed the conversation to people (nil while none did)
      t.string :handed_off_rule
      t.timestamps
    end
  end

  def create_messages
    create_table :automato_agents_playground_messages do |t|
      t.references :playground_session, null: false, index: { name: 'index_automato_agents_playground_messages_on_session_id' },
                                        foreign_key: { to_table: :automato_agents_playground_sessions, on_delete: :cascade }
      t.string :role, null: false
      t.text :content
      # the turn that wrote an agent message
      t.references :run, foreign_key: { to_table: :automato_agents_runs, on_delete: :nullify }
      t.timestamps
    end
  end

  def create_attachments
    create_table :automato_agents_playground_attachments do |t|
      t.references :playground_message, null: false, index: { name: 'index_automato_agents_playground_attachments_on_message_id' },
                                        foreign_key: { to_table: :automato_agents_playground_messages, on_delete: :cascade }
      t.string :file_type, null: false
      t.jsonb :meta, null: false, default: {}
      t.timestamps
    end
  end
end
