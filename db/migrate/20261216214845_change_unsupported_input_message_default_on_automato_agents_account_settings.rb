class ChangeUnsupportedInputMessageDefaultOnAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  # Audio, images, PDFs and text files are now read (media port), so the message only goes out
  # for what still cannot be opened. Accounts still on the old default get the new one.
  OLD_MESSAGE = 'Por enquanto só consigo ler mensagens de texto. Pode me escrever o que você precisa?'.freeze
  NEW_MESSAGE = 'Não consegui abrir o que você enviou. Pode me escrever o que você precisa?'.freeze

  def up
    change_column_default :automato_agents_account_settings, :unsupported_input_message, from: OLD_MESSAGE, to: NEW_MESSAGE
    replace_message(OLD_MESSAGE, NEW_MESSAGE)
  end

  def down
    change_column_default :automato_agents_account_settings, :unsupported_input_message, from: NEW_MESSAGE, to: OLD_MESSAGE
    replace_message(NEW_MESSAGE, OLD_MESSAGE)
  end

  private

  def replace_message(from, to)
    AutomatoAgents::AccountSetting.reset_column_information
    AutomatoAgents::AccountSetting.where(unsupported_input_message: from).find_each do |setting|
      setting.update!(unsupported_input_message: to)
    end
  end
end
