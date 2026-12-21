require 'rails_helper'

RSpec.describe AutomatoAgents::Usage::Report do
  let(:account) { create(:account, name: 'Clínica Sorriso') }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:november) { Date.new(2026, 11, 1)..Date.new(2026, 11, 30) }

  def sao_paulo(time)
    Time.find_zone!('America/Sao_Paulo').parse(time)
  end

  # an entry of cost_usd charged at 5 BRL with a 20% spread (nil cost: unknown, not charged)
  def entry(cost_usd, at: sao_paulo('2026-11-10 10:00'), billed: nil, owner: account, **attributes)
    billing = cost_usd ? { usd_brl_rate: 5, spread_percent: 20, billed_cost_brl: billed || (cost_usd * 6) } : {}
    create(:automato_agents_usage_entry, account: owner, cost_usd: cost_usd, created_at: at, input_tokens: 100, output_tokens: 10,
                                         **billing, **attributes)
  end

  def conversation_run
    AutomatoAgents::Run.create!(account: account, team: team, conversation: create(:conversation, account: account), status: 'succeeded')
  end

  def playground_run
    AutomatoAgents::Run.create!(account: account, team: team, playground_session: create(:automato_agents_playground_session, team: team),
                                status: 'succeeded')
  end

  describe '#totals' do
    it 'sums the calls, tokens, real cost, charge and margin of the period, and counts the calls of an unknown cost' do
      entry(1, run: conversation_run)
      entry(2, kind: 'summary')
      entry(nil)

      totals = described_class.new(days: november, account_id: account.id).totals

      expect(totals).to have_attributes(calls: 3, input_tokens: 300, output_tokens: 30, cost_usd: 3, billed_brl: 18, cost_brl: 15,
                                        unknown_cost_calls: 1, margin_brl: 3)
      expect(totals.billed_brl).to be_a(BigDecimal)
    end

    it 'takes the days of São Paulo, both ends inclusive, and only the account asked for' do
      entry(1, at: sao_paulo('2026-11-01 00:00'))
      entry(2, at: sao_paulo('2026-11-30 23:59'))
      entry(4, at: sao_paulo('2026-10-31 23:59'))
      entry(8, at: sao_paulo('2026-12-01 00:00'))
      entry(16, owner: create(:account))

      expect(described_class.new(days: november, account_id: account.id).totals.cost_usd).to eq(3)
      expect(described_class.new(days: november).totals.cost_usd).to eq(19)
      expect(described_class.new(days: Date.new(2026, 11, 30)..Date.new(2026, 11, 30)).totals.cost_usd).to eq(2)
    end

    it 'counts the entries of a known cost left without a charge (recorded by older code during a deploy)' do
      entry(1)
      create(:automato_agents_usage_entry, account: account, cost_usd: 2, created_at: sao_paulo('2026-11-10 10:00'))
      entry(nil)

      totals = described_class.new(days: november, account_id: account.id).totals

      expect(totals).to have_attributes(calls: 3, cost_usd: 3, billed_brl: 6, unknown_cost_calls: 1, unbilled_calls: 1)
    end

    it 'is all zeros without entries' do
      totals = described_class.new(days: november).totals

      expect(totals).to have_attributes(calls: 0, input_tokens: 0, output_tokens: 0, cost_usd: 0, billed_brl: 0, margin_brl: 0,
                                        unknown_cost_calls: 0, unbilled_calls: 0)
    end
  end

  it 'breaks the period down by kind' do
    entry(1)
    entry(2)
    entry(nil, kind: 'vision')

    rows = described_class.new(days: november, account_id: account.id).by_kind

    expect(rows.map { |row| [row.key, row.calls, row.cost_usd, row.billed_brl, row.unknown_cost_calls] })
      .to eq([['chat', 2, 3, 18, 0], ['vision', 1, 0, 0, 1]])
  end

  it 'breaks the period down by origin, the playground charged zero with a negative margin' do
    entry(1, run: conversation_run)
    entry(2, run: playground_run, billed: 0)
    entry(4)

    rows = described_class.new(days: november, account_id: account.id).by_origin

    expect(rows.map { |row| [row.key, row.calls, row.cost_usd, row.billed_brl, row.margin_brl] })
      .to eq([['conversation', 1, 1, 6, 1], ['knowledge', 1, 4, 24, 4], ['playground', 1, 2, 0, -10]])
  end

  it 'keeps the calls of a deleted conversation under conversations' do
    conversation = create(:conversation, account: account)
    run = AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'succeeded')
    entry(1, run: run, conversation_id: conversation.id)
    entry(4)

    conversation.destroy!

    rows = described_class.new(days: november, account_id: account.id).by_origin
    expect(rows.map { |row| [row.key, row.cost_usd] }).to eq([['conversation', 1], ['knowledge', 4]])
  end

  it 'breaks the period down by account, by name' do
    entry(1)
    entry(2, owner: create(:account, name: 'Academia Forte'))

    rows = described_class.new(days: november).by_account

    expect(rows.map { |row| [row.key.last, row.cost_usd] }).to eq([['Academia Forte', 2], ['Clínica Sorriso', 1]])
    expect(rows.last.key.first).to eq(account.id)
  end

  it 'reads each breakdown with a single aggregate query' do
    entry(1, run: conversation_run)
    entry(2, owner: create(:account))
    report = described_class.new(days: november)

    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == 'SCHEMA' }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      report.totals
      report.by_kind
      report.by_origin
      report.by_account
    end

    expect(queries.size).to eq(4)
    expect(queries).to all(include('SUM("automato_agents_usage_entries"."billed_cost_brl")'))
  end

  it 'knows the days of the current month in São Paulo' do
    travel_to(Time.utc(2026, 12, 1, 2, 59)) do
      expect(described_class.current_month).to eq(Date.new(2026, 11, 1)..Date.new(2026, 11, 30))
    end
  end
end
