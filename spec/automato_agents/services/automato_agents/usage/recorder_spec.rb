require 'rails_helper'

RSpec.describe AutomatoAgents::Usage::Recorder do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:tokens) { RubyLLM::Tokens.new(input: 12, output: 5, cache_read: 3, cache_write: 2, thinking: 1, reported_cost: reported_cost) }
  let(:message) { RubyLLM::Message.new(role: :assistant, content: 'Oi', tokens: tokens, model: model) }
  let(:reported_cost) { nil }
  let(:model) { 'x/unknown-model' }

  def record
    described_class.record!(account: account, model: model, message: message, team: team, conversation: conversation)
  end

  context 'when OpenRouter reported the cost' do
    let(:reported_cost) { 0.00012345 }

    it 'stores the exact cost as reported with the token counts' do
      entry = record

      expect(entry).to be_persisted
      expect(entry).to have_attributes(
        account_id: account.id, team_id: team.id, conversation_id: conversation.id,
        provider: 'openrouter', model: model, kind: 'chat', key_source: 'automato',
        input_tokens: 12, output_tokens: 5, cache_read_tokens: 3, cache_write_tokens: 2, thinking_tokens: 1,
        cost_source: 'reported'
      )
      expect(entry.reload.cost_usd).to eq(BigDecimal('0.00012345'))
    end
  end

  context 'when the cost is not reported and the model is not in the registry' do
    it 'stores an unknown cost as null' do
      entry = record

      expect(entry.cost_source).to eq('unknown')
      expect(entry.cost_usd).to be_nil
      expect(entry.input_tokens).to eq(12)
    end

    it 'warns that the usage is left out of the budget' do
      allow(Rails.logger).to receive(:warn).and_call_original

      entry = record

      expect(Rails.logger).to have_received(:warn)
        .with("[AutomatoAgents] usage recorded without cost account=#{account.id} usage_entry=#{entry.id}")
    end
  end

  context 'when the cost is not reported but the registry has pricing for the model' do
    let(:model) { 'google/gemini-2.5-flash-lite' }

    it 'stores the calculated cost as estimated' do
      registry = JSON.parse(File.read(RubyLLM.config.model_registry_file))
      pricing = registry.find { |entry| entry['id'] == model && entry['provider'] == 'openrouter' }&.dig('pricing', 'text_tokens', 'standard')
      expect(pricing).to be_present, "#{RubyLLM.config.model_registry_file} has no openrouter pricing for #{model}; pick a priced model"

      entry = record

      expect(entry.cost_source).to eq('estimated')
      expect(entry.cost_usd).to be_positive
      expect(entry.cost_usd).to eq(message.cost.total.to_d.round(8))
    end
  end

  it 'links the entry to the agent run' do
    run = AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running')

    entry = described_class.record!(account: account, model: model, message: message, run: run)

    expect(entry.run).to eq(run)
  end

  it 'accepts entries without team and conversation and with another kind' do
    entry = described_class.record!(account: account, model: model, message: message, kind: 'vision')

    expect(entry).to have_attributes(team_id: nil, conversation_id: nil, kind: 'vision')
  end

  describe 'billing' do
    let(:reported_cost) { 0.00012345 }

    def configure(**attributes)
      AutomatoAgents::AccountSetting.for(account).update!(**attributes)
    end

    it 'charges the real cost at the dollar rate of the account, without a spread by default' do
      configure(usd_brl_rate: 5.25)

      entry = record.reload

      # 0.00012345 * 5.25 = 0.0006481125
      expect(entry).to have_attributes(billed_cost_brl: BigDecimal('0.000648'), usd_brl_rate: BigDecimal('5.25'), spread_percent: 0)
    end

    it 'adds the spread of the account over the real cost' do
      configure(usd_brl_rate: 5, spread_percent: 30)

      entry = record.reload

      # 0.00012345 * 1.3 * 5 = 0.000802425
      expect(entry).to have_attributes(billed_cost_brl: BigDecimal('0.000802'), usd_brl_rate: 5, spread_percent: 30)
    end

    it 'uses the default dollar rate and no spread for an account without settings' do
      entry = record.reload

      # 0.00012345 * 5.5 = 0.000678975
      expect(entry).to have_attributes(billed_cost_brl: BigDecimal('0.000679'), usd_brl_rate: BigDecimal('5.5'), spread_percent: 0)
    end

    it 'keeps the charge of the previous entries when the dollar rate or the spread change' do
      configure(usd_brl_rate: 5, spread_percent: 0)
      before_change = record

      configure(usd_brl_rate: 6, spread_percent: 100)
      after_change = record

      expect(before_change.reload).to have_attributes(billed_cost_brl: BigDecimal('0.000617'), usd_brl_rate: 5, spread_percent: 0)
      expect(after_change.reload).to have_attributes(billed_cost_brl: BigDecimal('0.001481'), usd_brl_rate: 6, spread_percent: 100)
    end

    it 'charges nothing for a playground turn, keeping the dollar rate and the spread' do
      configure(usd_brl_rate: 5, spread_percent: 30)
      session = create(:automato_agents_playground_session, team: team)
      run = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running')

      entry = described_class.record!(account: account, model: model, message: message, team: team, run: run).reload

      expect(entry).to have_attributes(cost_usd: BigDecimal('0.00012345'), billed_cost_brl: 0, usd_brl_rate: 5, spread_percent: 30)
    end

    context 'when the cost is unknown' do
      let(:reported_cost) { nil }

      it 'leaves the entry out of the charge' do
        configure(usd_brl_rate: 5, spread_percent: 30)

        entry = record.reload

        expect(entry).to have_attributes(cost_usd: nil, billed_cost_brl: nil, usd_brl_rate: nil, spread_percent: nil)
      end
    end
  end

  it 'rejects unknown scope keys' do
    expect { described_class.record!(account: account, model: model, message: message, inbox: 1) }.to raise_error(ArgumentError)
  end
end
