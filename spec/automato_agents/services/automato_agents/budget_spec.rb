require 'rails_helper'

RSpec.describe AutomatoAgents::Budget do
  let(:account) { create(:account) }
  let(:budget) { described_class.new(account) }

  # an entry charged billed_brl (the real cost is irrelevant to the budget)
  def spend(billed_brl, at:, spender: account)
    create(:automato_agents_usage_entry, account: spender, cost_usd: 1, billed_cost_brl: billed_brl, created_at: at)
  end

  def sao_paulo(time)
    Time.find_zone!('America/Sao_Paulo').parse(time)
  end

  describe '#spent_brl' do
    before do
      create(:automato_agents_account_setting, account: account, usd_brl_rate: 5.25, monthly_budget_brl: 100)
    end

    it 'sums what was charged to the account in the current month, at the rate frozen in each entry' do
      travel_to(sao_paulo('2026-11-20 12:00')) do
        spend(7.875, at: sao_paulo('2026-11-01 00:00'))
        spend(1.3125, at: sao_paulo('2026-11-20 11:59'))
        create(:automato_agents_usage_entry, account: account, cost_usd: nil, billed_cost_brl: nil, created_at: sao_paulo('2026-11-10 10:00'))
        spend(47.25, at: sao_paulo('2026-11-10 10:00'), spender: create(:account))

        expect(budget.spent_brl).to be_a(BigDecimal)
        expect(budget.spent_brl).to eq(BigDecimal('9.1875'))
      end
    end

    it 'is a BigDecimal zero without usage' do
      expect(budget.spent_brl).to be_a(BigDecimal)
      expect(budget.spent_brl).to eq(0)
    end

    it 'does not count previous months' do
      travel_to(sao_paulo('2026-11-02 09:00')) do
        spend(3, at: sao_paulo('2026-10-31 23:59'))
        spend(2, at: sao_paulo('2026-09-15 12:00'))

        expect(budget.spent_brl).to eq(0)
      end
    end

    describe 'turn of the month in São Paulo' do
      # São Paulo is UTC-3, so the month turns at 03:00 UTC
      before { spend(5.25, at: Time.utc(2026, 12, 1, 2, 59)) }

      it 'still counts the previous month at 02:59 UTC of the 1st' do
        travel_to(Time.utc(2026, 12, 1, 2, 59, 30)) do
          expect(budget.spent_brl).to eq(BigDecimal('5.25'))
        end
      end

      it 'starts the new month at 03:00 UTC of the 1st' do
        travel_to(Time.utc(2026, 12, 1, 3, 0)) do
          spend(10.5, at: Time.utc(2026, 12, 1, 3, 0))

          expect(budget.spent_brl).to eq(BigDecimal('10.5'))
        end
      end
    end
  end

  describe '#status' do
    around do |example|
      travel_to(sao_paulo('2026-11-20 12:00')) { example.run }
    end

    def configure(**attributes)
      create(:automato_agents_account_setting, account: account, usd_brl_rate: 5, **attributes)
    end

    it 'is ok without a budget, whatever was spent' do
      configure(monthly_budget_brl: nil)
      spend(50_000, at: 1.hour.ago)

      expect(budget.status).to eq(:ok)
    end

    it 'is ok when the account has no setting' do
      spend(50_000, at: 1.hour.ago)

      expect(budget.status).to eq(:ok)
    end

    it 'is ok while the spending is below the budget' do
      configure(monthly_budget_brl: 10)
      spend(9.95, at: 1.hour.ago)

      expect(budget.status).to eq(:ok)
    end

    it 'is exceeded once the spending reaches the budget' do
      configure(monthly_budget_brl: 10)
      spend(10, at: 1.hour.ago)

      expect(budget.status).to eq(:exceeded)
    end

    it 'is exceeded above the budget' do
      configure(monthly_budget_brl: 10)
      spend(15, at: 1.hour.ago)

      expect(budget.status).to eq(:exceeded)
    end

    it 'is ok again in a new month' do
      configure(monthly_budget_brl: 10)
      spend(15, at: sao_paulo('2026-10-31 23:59'))

      expect(budget.status).to eq(:ok)
    end

    describe 'with the entries the recorder charges' do
      let(:team) { create(:automato_agents_team, account: account) }

      # an AI call of cost_usd (nil: unknown cost) recorded with the current rate and spread of the account
      def call_ai(cost_usd, run: nil)
        tokens = RubyLLM::Tokens.new(input: 10, output: 5, reported_cost: cost_usd)
        message = RubyLLM::Message.new(role: :assistant, content: 'Oi', tokens: tokens, model: 'x/unknown-model')
        AutomatoAgents::Usage::Recorder.record!(account: account, model: 'x/unknown-model', message: message, team: team, run: run)
      end

      def conversation_run
        AutomatoAgents::Run.create!(account: account, team: team, conversation: create(:conversation, account: account), status: 'succeeded')
      end

      it 'leaves the playground turns out, which stay in the ledger, while the conversation turns count' do
        configure(monthly_budget_brl: 10)
        session = create(:automato_agents_playground_session, team: team)
        playground_run = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'succeeded')
        call_ai(50, run: playground_run)
        call_ai(1, run: conversation_run)

        expect(budget.status).to eq(:ok)
        expect(budget.spent_brl).to eq(5)
        expect(AutomatoAgents::UsageEntry.where(account: account).sum(:cost_usd)).to eq(51)

        call_ai(1, run: conversation_run)

        expect(described_class.new(account).status).to eq(:exceeded)
      end

      it 'counts the spread, which exceeds a budget the real cost alone would not' do
        configure(monthly_budget_brl: 10, spread_percent: 10)
        call_ai(1.9)

        # 1.9 USD is 9.5 BRL at cost, 10.45 BRL charged with the spread
        expect(budget.spent_brl).to eq(BigDecimal('10.45'))
        expect(budget.status).to eq(:exceeded)
      end

      it 'leaves the calls of an unknown cost out' do
        configure(monthly_budget_brl: 10)
        call_ai(1.9)
        call_ai(nil)

        expect(budget.spent_brl).to eq(BigDecimal('9.5'))
        expect(budget.status).to eq(:ok)
      end

      it 'keeps what was charged when the dollar rate changes in the month' do
        configure(monthly_budget_brl: 10)
        call_ai(1.9)
        AutomatoAgents::AccountSetting.for(account).update!(usd_brl_rate: 6)

        expect(described_class.new(account).spent_brl).to eq(BigDecimal('9.5'))
      end
    end

    it 'is exceeded from the start with a zero budget' do
      configure(monthly_budget_brl: 0)

      expect(budget.status).to eq(:exceeded)
    end
  end
end
