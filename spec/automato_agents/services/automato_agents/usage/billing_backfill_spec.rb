require 'rails_helper'

RSpec.describe AutomatoAgents::Usage::BillingBackfill do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }

  def entry(cost_usd, **attributes)
    create(:automato_agents_usage_entry, account: account, cost_usd: cost_usd, **attributes)
  end

  it 'charges the entries of a known cost at the current dollar rate of their account, without a spread' do
    create(:automato_agents_account_setting, account: account, usd_brl_rate: 5.25, spread_percent: 40)
    other_account = create(:account)
    conversation_run = AutomatoAgents::Run.create!(account: account, team: team, conversation: create(:conversation, account: account),
                                                   status: 'succeeded')
    turn_entry = entry(BigDecimal('0.00012345'), run: conversation_run)
    knowledge_entry = entry(BigDecimal('0.004'))
    without_setting = create(:automato_agents_usage_entry, account: other_account, cost_usd: 1)

    described_class.perform

    # 0.00012345 * 5.25 = 0.0006481125; 0.004 * 5.25 = 0.021
    expect(turn_entry.reload).to have_attributes(billed_cost_brl: BigDecimal('0.000648'), usd_brl_rate: BigDecimal('5.25'), spread_percent: 0)
    expect(knowledge_entry.reload).to have_attributes(billed_cost_brl: BigDecimal('0.021'), usd_brl_rate: BigDecimal('5.25'), spread_percent: 0)
    expect(without_setting.reload).to have_attributes(billed_cost_brl: BigDecimal('5.5'), usd_brl_rate: BigDecimal('5.5'), spread_percent: 0)
  end

  it 'charges the playground entries zero, keeping the rate' do
    create(:automato_agents_account_setting, account: account, usd_brl_rate: 5)
    session = create(:automato_agents_playground_session, team: team)
    playground_run = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'succeeded')
    playground_entry = entry(2, run: playground_run)

    described_class.perform

    expect(playground_entry.reload).to have_attributes(billed_cost_brl: 0, usd_brl_rate: 5, spread_percent: 0)
  end

  it 'leaves the entries of an unknown cost and the ones already charged as they are' do
    create(:automato_agents_account_setting, account: account, usd_brl_rate: 5)
    unknown = entry(nil)
    charged = entry(1, billed_cost_brl: 7, usd_brl_rate: 6, spread_percent: 16.67)

    expect { described_class.perform }.not_to(change { [unknown.reload.attributes, charged.reload.attributes] })
    expect(unknown).to have_attributes(billed_cost_brl: nil, usd_brl_rate: nil, spread_percent: nil)
  end
end
