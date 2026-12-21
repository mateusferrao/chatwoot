# == Schema Information
#
# Table name: automato_agents_usage_entries
#
#  id                 :bigint           not null, primary key
#  billed_cost_brl    :decimal(14, 6)
#  cache_read_tokens  :integer          default(0), not null
#  cache_write_tokens :integer          default(0), not null
#  cost_source        :string           not null
#  cost_usd           :decimal(14, 8)
#  created_at         :datetime         not null
#  input_tokens       :integer          default(0), not null
#  key_source         :string           default("automato"), not null
#  kind               :string           not null
#  model              :string           not null
#  output_tokens      :integer          default(0), not null
#  provider           :string           not null
#  spread_percent     :decimal(6, 2)
#  thinking_tokens    :integer          default(0), not null
#  usd_brl_rate       :decimal(10, 4)
#  account_id         :bigint           not null
#  conversation_id    :bigint
#  run_id             :bigint
#  team_id            :bigint
#
# Indexes
#
#  idx_on_account_id_created_at_f49dd83df0       (account_id,created_at)
#  index_automato_agents_usage_entries_on_run_id  (run_id)
#
class AutomatoAgents::UsageEntry < ApplicationRecord
  KINDS = %w[chat summary embedding transcription vision ocr].freeze
  COST_SOURCES = %w[reported estimated unknown].freeze
  KEY_SOURCES = %w[automato].freeze
  # Where a call came from, derived from the entry and its run: a playground turn, a conversation turn
  # (also when the conversation was deleted, which deletes its runs and leaves the entry without run but
  # with its conversation_id), or the knowledge base ingestion (no run nor conversation).
  ORIGINS = %w[conversation playground knowledge].freeze
  # BRL charged with six decimals: a call costs fractions of a cent.
  BILLED_SCALE = 6

  belongs_to :account
  belongs_to :run, class_name: 'AutomatoAgents::Run', optional: true, inverse_of: :usage_entries

  validates :provider, :model, presence: true
  validates :kind, inclusion: { in: KINDS }
  validates :cost_source, inclusion: { in: COST_SOURCES }
  validates :key_source, inclusion: { in: KEY_SOURCES }

  # The origin of each entry (ORIGINS) as a SQL expression over the entry and its joined run, for
  # grouping: left_joins(:run).group(origin_expression).
  def self.origin_expression
    runs = AutomatoAgents::Run.arel_table
    Arel::Nodes::Case.new
                     .when(runs[:playground_session_id].not_eq(nil)).then('playground')
                     .when(arel_table[:conversation_id].not_eq(nil).or(runs[:conversation_id].not_eq(nil))).then('conversation')
                     .else('knowledge')
  end

  # What the Automato charges for the call: the real cost plus the spread, in BRL at the dollar rate,
  # frozen with the rate and the spread used, so changing them later never rewrites the entry. An
  # unknown cost stays out (all nil), and the playground, a tool of the Automato team, is charged
  # zero (the rate and the spread are still kept).
  def assign_billing(usd_brl_rate:, spread_percent:)
    return if cost_usd.nil?

    self.usd_brl_rate = usd_brl_rate
    self.spread_percent = spread_percent
    self.billed_cost_brl = playground? ? 0 : (cost_usd * (1 + (self.spread_percent / 100)) * self.usd_brl_rate).round(BILLED_SCALE)
  end

  def playground?
    run&.playground_session_id.present?
  end
end
