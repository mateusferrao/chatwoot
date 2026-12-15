class AddUnsupportedInputMessageToAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  def change
    add_column :automato_agents_account_settings, :unsupported_input_message, :text,
               null: false, default: 'Por enquanto só consigo ler mensagens de texto. Pode me escrever o que você precisa?'
  end
end
