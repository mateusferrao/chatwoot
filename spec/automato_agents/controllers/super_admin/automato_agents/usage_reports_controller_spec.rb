require 'rails_helper'

RSpec.describe 'Super Admin automato agents usage reports', type: :request do
  let(:account) { create(:account, name: 'Clínica Sorriso') }
  let(:other_account) { create(:account, name: 'Academia Forte') }
  let(:team) { create(:automato_agents_team, account: account) }

  before do
    create(:automato_agents_account_setting, account: account)
    create(:automato_agents_account_setting, account: other_account)
  end

  def sao_paulo(time)
    Time.find_zone!('America/Sao_Paulo').parse(time)
  end

  # cost_usd charged at 5 BRL with a 20% spread (nil: an unknown cost, not charged)
  def entry(cost_usd, at: sao_paulo('2026-11-10 10:00'), owner: account, billed: nil, **attributes)
    billing = cost_usd ? { usd_brl_rate: 5, spread_percent: 20, billed_cost_brl: billed || (cost_usd * 6) } : {}
    create(:automato_agents_usage_entry, account: owner, cost_usd: cost_usd, created_at: at, input_tokens: 1_000, output_tokens: 100,
                                         **billing, **attributes)
  end

  def report(**params)
    get '/super_admin/automato_agents/usage_reports', params: params
  end

  # the text of the totals card, without tags and extra spaces
  def totals_text
    card = response.body[%r{Period totals.*?</section>}m]
    ActionController::Base.helpers.strip_tags(card).squish
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects without showing the report' do
      report
      expect(response).to have_http_status(:redirect)

      sign_in(create(:user, account: account, role: :administrator), scope: :user)
      report
      expect(response).to have_http_status(:redirect)
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(create(:super_admin), scope: :super_admin)
    end

    around do |example|
      travel_to(sao_paulo('2026-11-20 12:00')) { example.run }
    end

    it 'shows the totals of the current month of all the accounts by default' do
      entry(1)
      entry(2, owner: other_account)
      entry(nil)
      entry(64, at: sao_paulo('2026-10-31 23:59'))

      report

      expect(response).to have_http_status(:success)
      expect(response.body).to include('AI costs', 'All accounts, 2026-11-01 to 2026-11-30',
                                       'value="2026-11-01"', 'value="2026-11-30"')
      expect(totals_text).to include('Calls 3', 'Input tokens 3,000', 'Output tokens 300', 'Real cost (USD) US$ 3.000000',
                                     'Charged (BRL) R$ 18.00', 'Estimated margin (BRL) R$ 3.00', 'Calls without a known cost 1')
    end

    it 'highlights the calls without a known cost only when there are some' do
      entry(1)

      report
      expect(totals_text).to include('Calls without a known cost 0')
      expect(totals_text).not_to include('out of the charge and the budget')

      entry(nil)
      report
      expect(totals_text).to include('Calls without a known cost 1 out of the charge and the budget')
    end

    it 'breaks the period down by kind, origin and account' do
      run = AutomatoAgents::Run.create!(account: account, team: team, conversation: create(:conversation, account: account), status: 'succeeded')
      playground_run = AutomatoAgents::Run.create!(account: account, team: team, status: 'succeeded',
                                                   playground_session: create(:automato_agents_playground_session, team: team))
      entry(1, run: run)
      entry(2, run: playground_run, billed: 0, kind: 'vision')
      entry(4, kind: 'ocr', owner: other_account)

      report

      body = response.body
      expect(body).to include('By kind', 'Chat', 'Image description', 'PDF reading')
      expect(body).to include('By origin', 'Conversations', 'Playground', 'Knowledge base ingestion', '-R$ 10.00')
      expect(body).to include('By account', 'Academia Forte', 'Clínica Sorriso',
                              "/super_admin/automato_agents/usage_reports?account_id=#{account.id}&amp;from=2026-11-01&amp;to=2026-11-30")
      expect(body.index('Academia Forte')).to be < body.index('Clínica Sorriso')
    end

    it 'filters by account, without the breakdown by account' do
      entry(1)
      entry(2, owner: other_account)

      report(account_id: account.id)

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Clínica Sorriso, 2026-11-01 to 2026-11-30')
      expect(totals_text).to include('Calls 1', 'US$ 1.000000')
      expect(response.body).not_to include('By account')
    end

    it 'filters by period in days of São Paulo, both ends inclusive' do
      entry(1, at: sao_paulo('2026-09-01 00:00'))
      entry(2, at: sao_paulo('2026-09-30 23:59'))
      entry(4, at: sao_paulo('2026-10-01 00:00'))

      report(from: '2026-09-01', to: '2026-09-30')

      expect(response.body).to include('All accounts, 2026-09-01 to 2026-09-30')
      expect(totals_text).to include('Calls 2', 'US$ 3.000000')
    end

    it 'says when the period has no AI calls' do
      report

      expect(response).to have_http_status(:success)
      expect(totals_text).to include('Calls 0', 'R$ 0.00')
      expect(response.body).to include('No AI calls in this period.')
    end

    it 'rejects a malformed day, a period that ends before it starts, an account that does not exist and a filter that is not a single value' do
      report(from: '20/11/2026')
      expect(response).to have_http_status(:unprocessable_entity)

      report(from: '2026-11-20', to: '2026-11-19')
      expect(response).to have_http_status(:unprocessable_entity)

      report(account_id: Account.maximum(:id).to_i + 1)
      expect(response).to have_http_status(:unprocessable_entity)

      %w[abc 12abc].each do |account_id|
        report(account_id: account_id)
        expect(response).to have_http_status(:unprocessable_entity)
      end

      get '/super_admin/automato_agents/usage_reports?from[]=2026-11-01'
      expect(response).to have_http_status(:unprocessable_entity)

      get "/super_admin/automato_agents/usage_reports?account_id[x]=#{account.id}"
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'lists and filters an account with entries but without the agents layer, whose link in the breakdown works' do
      unconfigured = create(:account, name: 'Sem Configuração')
      entry(2, owner: unconfigured)

      report
      expect(response.body).to include(%(<option value="#{unconfigured.id}">Sem Configuração</option>),
                                       "/super_admin/automato_agents/usage_reports?account_id=#{unconfigured.id}&amp;from=2026-11-01")

      report(account_id: unconfigured.id, from: '2026-11-01', to: '2026-11-30')
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Sem Configuração, 2026-11-01 to 2026-11-30')
      expect(totals_text).to include('Calls 1', 'US$ 2.000000')

      report(from: '2026-12-01', to: '2026-12-31')
      expect(response.body).not_to include('Sem Configuração')

      # filtered on a period without its entries, the account stays picked in the select
      report(account_id: unconfigured.id, from: '2026-12-01', to: '2026-12-31')
      expect(response.body).to include(%(<option selected="selected" value="#{unconfigured.id}">Sem Configuração</option>))
    end

    it 'highlights the entries of a known cost left without a charge' do
      entry(1)
      report
      expect(totals_text).to include('Calls with a cost and no charge 0')
      expect(totals_text).not_to include('BillingBackfill')

      create(:automato_agents_usage_entry, account: account, cost_usd: 2, created_at: sao_paulo('2026-11-10 10:00'))
      report
      expect(totals_text).to include('Calls with a cost and no charge 1 recorded by an older version', 'AutomatoAgents::Usage::BillingBackfill')
    end

    it 'is in the navigation' do
      get '/super_admin/automato_agents/runs'

      expect(response.body).to include('href="/super_admin/automato_agents/usage_reports"', 'i-lucide-receipt-text')
    end
  end
end
