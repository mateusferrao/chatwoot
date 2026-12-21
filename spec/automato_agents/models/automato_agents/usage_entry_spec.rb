require 'rails_helper'

RSpec.describe AutomatoAgents::UsageEntry do
  let(:entry) { build(:automato_agents_usage_entry) }

  it 'is valid with the factory defaults' do
    expect(entry).to be_valid
    expect(entry.key_source).to eq('automato')
    expect(entry.input_tokens).to eq(0)
    expect(entry.cost_usd).to be_nil
  end

  it 'only accepts the documented kinds' do
    AutomatoAgents::UsageEntry::KINDS.each do |kind|
      expect(build(:automato_agents_usage_entry, kind: kind)).to be_valid
    end
    expect(build(:automato_agents_usage_entry, kind: 'audio')).not_to be_valid
  end

  it 'only accepts the documented cost sources' do
    AutomatoAgents::UsageEntry::COST_SOURCES.each do |source|
      expect(build(:automato_agents_usage_entry, cost_source: source)).to be_valid
    end
    expect(build(:automato_agents_usage_entry, cost_source: 'guess')).not_to be_valid
  end

  it 'only accepts the documented key sources' do
    expect(build(:automato_agents_usage_entry, key_source: 'customer')).not_to be_valid
  end

  it 'keeps the cost with 8 decimal places' do
    saved = create(:automato_agents_usage_entry, cost_usd: BigDecimal('0.00012345'))

    expect(saved.reload.cost_usd).to eq(BigDecimal('0.00012345'))
  end

  describe '.origin_expression' do
    it 'groups the entries by conversation, playground and knowledge ingestion, from their run' do
      account = create(:account)
      team = create(:automato_agents_team, account: account)
      conversation_run = AutomatoAgents::Run.create!(account: account, team: team, conversation: create(:conversation, account: account),
                                                     status: 'succeeded')
      playground_run = AutomatoAgents::Run.create!(account: account, team: team, status: 'succeeded',
                                                   playground_session: create(:automato_agents_playground_session, team: team))
      create_list(:automato_agents_usage_entry, 2, account: account, run: conversation_run)
      create(:automato_agents_usage_entry, account: account, run: playground_run)
      create(:automato_agents_usage_entry, account: account)

      origin = described_class.origin_expression
      counts = described_class.where(account: account).left_joins(:run).group(origin).count

      expect(counts).to eq('conversation' => 2, 'playground' => 1, 'knowledge' => 1)
    end

    it 'keeps the entries of a deleted conversation as conversation, though their run is gone' do
      account = create(:account)
      team = create(:automato_agents_team, account: account)
      conversation = create(:conversation, account: account)
      run = AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'succeeded')
      entry = create(:automato_agents_usage_entry, account: account, run: run, conversation_id: conversation.id)

      conversation.destroy!

      expect(entry.reload.run_id).to be_nil
      origin = described_class.origin_expression
      expect(described_class.where(account: account).left_joins(:run).group(origin).count).to eq('conversation' => 1)
    end
  end
end
