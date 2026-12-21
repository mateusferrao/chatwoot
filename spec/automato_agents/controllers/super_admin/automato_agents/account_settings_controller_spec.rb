require 'rails_helper'

RSpec.describe 'Super Admin automato agents account settings', type: :request do
  let(:super_admin) { create(:super_admin) }
  let(:account) { create(:account, name: 'Loja Automato') }
  let(:inbox) { create(:inbox, account: account) }
  let(:team) { create(:automato_agents_team, account: account, enabled: true) }

  def create_setting(**attributes)
    post '/super_admin/automato_agents/account_settings', params: { automato_agents_account_setting: attributes }
  end

  def update_setting(setting, **attributes)
    patch "/super_admin/automato_agents/account_settings/#{setting.id}", params: { automato_agents_account_setting: attributes }
  end

  def provisioned_team
    create(:automato_agents_team_inbox, team: team, inbox: inbox)
    AutomatoAgents::Teams::ProvisionService.new(team).perform
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects without changing the settings' do
      get '/super_admin/automato_agents/account_settings'
      expect(response).to have_http_status(:redirect)

      create_setting(account_id: account.id, enabled: '1')
      expect(response).to have_http_status(:redirect)
      expect(AutomatoAgents::AccountSetting.count).to eq(0)
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(super_admin, scope: :super_admin)
    end

    it 'lists, shows and edits the settings with the budget fields' do
      setting = create(:automato_agents_account_setting, account: account, monthly_budget_brl: 150)

      get '/super_admin/automato_agents/account_settings'
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Loja Automato')

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('150')

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Agents module enabled', 'automato_agents_account_setting[budget_policy]',
                                       'automato_agents_account_setting[cheaper_model]')
    end

    it 'shows the budget policies by their translated names' do
      setting = create(:automato_agents_account_setting, account: account, budget_policy: 'cheaper_model')

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response.body).to include('<option selected="selected" value="cheaper_model">Answer with the cheaper model</option>',
                                       '<option value="handoff">Hand off to humans</option>',
                                       '<option value="alert_only">Only alert</option>')

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Answer with the cheaper model')

      get '/super_admin/automato_agents/account_settings'
      expect(response.body).to include('Answer with the cheaper model')
    end

    it 'shows the spend of the current month with the budget and a link to the AI costs report of the account' do
      setting = create(:automato_agents_account_setting, account: account, monthly_budget_brl: 150)
      sao_paulo = Time.find_zone!('America/Sao_Paulo')
      travel_to(sao_paulo.parse('2026-11-20 12:00')) do
        create(:automato_agents_usage_entry, account: account, cost_usd: 2, usd_brl_rate: 5, spread_percent: 20, billed_cost_brl: 12,
                                             created_at: sao_paulo.parse('2026-11-02 08:00'))
        create(:automato_agents_usage_entry, account: account, cost_usd: 64, usd_brl_rate: 5, spread_percent: 20, billed_cost_brl: 384,
                                             created_at: sao_paulo.parse('2026-10-31 23:00'))
        create(:automato_agents_usage_entry, account: create(:account), cost_usd: 8, billed_cost_brl: 48)

        get "/super_admin/automato_agents/account_settings/#{setting.id}"
      end

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Spend this month', 'R$ 12.00 charged (real cost US$ 2.000000)', 'Budget: R$ 150.00',
                                       "/super_admin/automato_agents/usage_reports?account_id=#{account.id}")
    end

    it 'shows no budget next to the spend of an account without one' do
      setting = create(:automato_agents_account_setting, account: account)

      get "/super_admin/automato_agents/account_settings/#{setting.id}"

      expect(response.body).to include('R$ 0.00 charged (real cost US$ 0.000000)', 'No budget')
    end

    it 'edits the spread, with its hint, and rejects one out of range' do
      setting = create(:automato_agents_account_setting, account: account)

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response.body).to include('automato_agents_account_setting[spread_percent]',
                                       'margin over the real cost; applies to the entries recorded from now on')

      update_setting(setting, spread_percent: '35.5')
      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting.reload.spread_percent).to eq(BigDecimal('35.5'))

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Spread (%, 0 to 1000)', '35.5')

      update_setting(setting, spread_percent: '1000.01')
      expect(response).to have_http_status(:unprocessable_entity)
      expect(setting.reload.spread_percent).to eq(BigDecimal('35.5'))
    end

    it 'offers on the new form only the accounts without a setting' do
      create(:automato_agents_account_setting, account: create(:account, name: 'Já configurada'))
      account

      get '/super_admin/automato_agents/account_settings/new'

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Loja Automato')
      expect(response.body).not_to include('Já configurada')
    end

    it 'creates the setting with every business field and activates the team links' do
      provisioned_team

      create_setting(account_id: account.id, enabled: '1', default_model: 'openai/gpt-5-mini', cheaper_model: 'google/gemini-2.5-flash-lite',
                     fallback_message: 'Já te passo para a equipe.', budget_exceeded_message: 'Vou te passar para a equipe.',
                     monthly_budget_brl: '200.50', usd_brl_rate: '5.4', budget_policy: 'cheaper_model', debounce_seconds: '12')

      setting = AutomatoAgents::AccountSetting.find_by!(account_id: account.id)
      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting).to have_attributes(enabled: true, default_model: 'openai/gpt-5-mini', fallback_message: 'Já te passo para a equipe.',
                                         budget_exceeded_message: 'Vou te passar para a equipe.', monthly_budget_brl: BigDecimal('200.5'),
                                         usd_brl_rate: BigDecimal('5.4'), budget_policy: 'cheaper_model', debounce_seconds: 12)
      expect(inbox.reload.agent_bot_inbox).to be_active
    end

    it 'disables the module: team links inactive' do
      provisioned_team
      setting = create(:automato_agents_account_setting, account: account, enabled: true)
      expect(inbox.reload.agent_bot_inbox).to be_active

      update_setting(setting, enabled: '0')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(inbox.reload.agent_bot_inbox).to be_inactive
    end

    it 'disables the module through the form even when a team fails, alerting about it' do
      provisioned_team
      other_team = create(:automato_agents_team, account: account, enabled: true)
      other_inbox = create(:inbox, account: account)
      create(:automato_agents_team_inbox, team: other_team, inbox: other_inbox)
      setting = create(:automato_agents_account_setting, account: account, enabled: true)
      expect([inbox, other_inbox].map { |item| item.reload.agent_bot_inbox }).to all(be_active)
      allow(AutomatoAgents::Teams::ProvisionService).to receive(:new).and_wrap_original do |original, provisioned|
        raise AutomatoAgents::Teams::InboxBotConflictError, inbox if provisioned.id == team.id

        original.call(provisioned)
      end

      update_setting(setting, enabled: '0')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(flash[:error]).to start_with('Saved, but provisioning failed: The inbox &#39;')
      expect(setting.reload.enabled).to be(false)
      expect([inbox, other_inbox].map { |item| item.reload.agent_bot_inbox }).to all(be_inactive)
    end

    it 'shows the blank required fields and an invalid budget as form errors' do
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, default_model: '', cheaper_model: '', fallback_message: '', budget_exceeded_message: '',
                              monthly_budget_brl: '-1', budget_policy: 'block')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include("Default model can't be blank", "Cheaper model can't be blank",
                                                         "Fallback message can't be blank", "Budget exceeded message can't be blank",
                                                         'Monthly budget (BRL) must be greater than or equal to 0',
                                                         'Budget policy is not included in the list')
      expect(setting.reload.default_model).to eq('google/gemini-3.1-flash-lite')
    end

    it 'shows and edits the debounce of the account' do
      setting = create(:automato_agents_account_setting, account: account, debounce_seconds: 20)

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Agent wait (seconds)', '20')

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response.body).to include('automato_agents_account_setting[debounce_seconds]')

      update_setting(setting, debounce_seconds: '30')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting.reload.debounce_seconds).to eq(30)
    end

    it 'shows and edits the history messages limit of the account' do
      setting = create(:automato_agents_account_setting, account: account, history_messages_limit: 12)

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Messages in the history', '12')

      update_setting(setting, history_messages_limit: '40')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting.reload.history_messages_limit).to eq(40)
    end

    it 'shows an invalid history messages limit as a form error' do
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, history_messages_limit: '101')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include('Messages in the history must be less than or equal to 100')
      expect(setting.reload.history_messages_limit).to eq(20)
    end

    it 'shows an invalid debounce as a form error' do
      setting = create(:automato_agents_account_setting, account: account)

      {
        '0' => 'must be greater than or equal to 1',
        '61' => 'must be less than or equal to 60',
        'abc' => 'is not a number'
      }.each do |seconds, error|
        update_setting(setting, debounce_seconds: seconds)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(CGI.unescapeHTML(response.body)).to include("Agent wait (seconds) #{error}")
        expect(setting.reload.debounce_seconds).to eq(8)
      end
    end

    it 'shows an invalid debounce on the new form' do
      create_setting(account_id: account.id, debounce_seconds: '0')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include('Agent wait (seconds) must be greater than or equal to 1')
      expect(AutomatoAgents::AccountSetting.count).to eq(0)
    end

    it 'shows and edits the media settings of the account' do
      setting = create(:automato_agents_account_setting, account: account)

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Media model (audio, image and PDF)', 'google/gemini-2.5-flash-lite', 'PDF engine',
                                       'Built-in model reader (cheapest)',
                                       'Largest media file (MB)')

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response.body).to include('automato_agents_account_setting[media_model]', 'automato_agents_account_setting[media_max_file_mb]',
                                       '<option selected="selected" value="native">Built-in model reader (cheapest)</option>',
                                       '<option value="mistral-ocr">Mistral OCR (US$ 2 per 1,000 pages)</option>')

      update_setting(setting, media_model: 'google/gemini-3.1-flash-lite', pdf_engine: 'mistral-ocr', media_max_file_mb: '10')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting.reload).to have_attributes(media_model: 'google/gemini-3.1-flash-lite', pdf_engine: 'mistral-ocr', media_max_file_mb: 10)
    end

    it 'shows and edits the knowledge search settings of the account' do
      setting = create(:automato_agents_account_setting, account: account)

      get "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response.body).to include('Knowledge chunks per answer (1 to 10)', 'Minimum knowledge similarity (0 to 1)',
                                       'When the answer is not known', 'Diga que não tem essa informação')

      get "/super_admin/automato_agents/account_settings/#{setting.id}/edit"
      expect(response.body).to include('automato_agents_account_setting[knowledge_top_k]',
                                       'automato_agents_account_setting[knowledge_min_similarity]',
                                       'automato_agents_account_setting[unknown_answer_guide]')

      update_setting(setting, knowledge_top_k: '3', knowledge_min_similarity: '0.45',
                              unknown_answer_guide: 'Peça o e-mail e diga que a equipe retorna.')

      expect(response).to redirect_to("/super_admin/automato_agents/account_settings/#{setting.id}")
      expect(setting.reload).to have_attributes(knowledge_top_k: 3, knowledge_min_similarity: BigDecimal('0.45'),
                                                unknown_answer_guide: 'Peça o e-mail e diga que a equipe retorna.')
    end

    it 'shows invalid knowledge search settings as form errors' do
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, knowledge_top_k: '11', knowledge_min_similarity: '1.5', unknown_answer_guide: '')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include('Knowledge chunks per answer (1 to 10) must be less than or equal to 10',
                                                         'Minimum knowledge similarity (0 to 1) must be less than or equal to 1',
                                                         "When the answer is not known (guide for the agent) can't be blank")
      expect(setting.reload).to have_attributes(knowledge_top_k: 5, knowledge_min_similarity: BigDecimal('0.3'))
    end

    it 'shows invalid media settings as form errors' do
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, media_model: '', pdf_engine: 'tesseract', media_max_file_mb: '21')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include("Media model (audio, image and PDF) can't be blank",
                                                         'PDF engine is not included in the list',
                                                         'Largest media file (MB) must be less than or equal to 20')
      expect(setting.reload).to have_attributes(pdf_engine: 'native', media_max_file_mb: 15)
    end

    it 'shows a team that cannot serve its inbox as a form error instead of enabling the module' do
      create(:automato_agents_team_inbox, team: team, inbox: inbox)
      create(:agent_bot_inbox, inbox: inbox, agent_bot: create(:agent_bot, account: account), account: account)
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, enabled: '1')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('is already linked to another bot')
      expect(setting.reload.enabled).to be(false)
    end

    it 'does not change the account of a setting nor offer deleting it' do
      setting = create(:automato_agents_account_setting, account: account)

      update_setting(setting, account_id: create(:account).id)
      expect(setting.reload.account_id).to eq(account.id)

      delete "/super_admin/automato_agents/account_settings/#{setting.id}"
      expect(response).to have_http_status(:not_found)
      expect(AutomatoAgents::AccountSetting.exists?(setting.id)).to be(true)
    end
  end
end
