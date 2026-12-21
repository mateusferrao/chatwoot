class ChangeUnknownAnswerGuideDefaultOnAutomatoAgentsAccountSettings < ActiveRecord::Migration[8.0]
  # The agent no longer promises to check with the team and come back: a person is reached only
  # through a handoff rule. Accounts still on the old default get the new one; customized guides stay.
  OLD_GUIDE = 'Diga que vai confirmar com a equipe e siga entendendo a necessidade do cliente.'.freeze
  NEW_GUIDE = 'Diga que não tem essa informação e siga entendendo a necessidade do cliente.'.freeze

  def up
    change_column_default :automato_agents_account_settings, :unknown_answer_guide, from: OLD_GUIDE, to: NEW_GUIDE
    replace_guide(OLD_GUIDE, NEW_GUIDE)
  end

  def down
    change_column_default :automato_agents_account_settings, :unknown_answer_guide, from: NEW_GUIDE, to: OLD_GUIDE
    replace_guide(NEW_GUIDE, OLD_GUIDE)
  end

  private

  def replace_guide(from, to)
    AutomatoAgents::AccountSetting.reset_column_information
    AutomatoAgents::AccountSetting.where(unknown_answer_guide: from).find_each do |setting|
      setting.update!(unknown_answer_guide: to)
    end
  end
end
