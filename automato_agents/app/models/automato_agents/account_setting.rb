# == Schema Information
#
# Table name: automato_agents_account_settings
#
#  id                      :bigint           not null, primary key
#  budget_exceeded_message :text             default("No momento vou te passar para alguém da nossa equipe, que já vai te responder."), not null
#  budget_policy           :string           default("handoff"), not null
#  cheaper_model           :string           default("google/gemini-2.5-flash-lite"), not null
#  debounce_seconds        :integer          default(8), not null
#  default_model           :string           default("google/gemini-3.1-flash-lite"), not null
#  embedding_model         :string           default("openai/text-embedding-3-small"), not null
#  enabled                 :boolean          default(FALSE), not null
#  fallback_message        :text             default("Desculpe, tive um problema por aqui. Vou te passar para alguém da nossa equipe."), not null
#  history_messages_limit  :integer          default(20), not null
#  knowledge_max_file_mb   :integer          default(20), not null
#  knowledge_min_similarity :decimal(3, 2)  default(0.3), not null
#  knowledge_pdf_engine    :string           default("mistral-ocr"), not null
#  knowledge_top_k         :integer          default(5), not null
#  media_max_file_mb       :integer          default(15), not null
#  media_model             :string           default("google/gemini-2.5-flash-lite"), not null
#  monthly_budget_brl      :decimal(12, 2)
#  pdf_engine              :string           default("native"), not null
#  spread_percent          :decimal(6, 2)    default(0.0), not null
#  usd_brl_rate            :decimal(10, 4)   default(5.5), not null
#  created_at              :datetime         not null
#  unknown_answer_guide    :text             default("Diga que não tem essa informação e siga entendendo a necessidade do cliente."), not null
#  unsupported_input_message :text           default("Não consegui abrir o que você enviou. Pode me escrever o que você precisa?"), not null
#  updated_at              :datetime         not null
#  account_id              :bigint           not null
#
# Indexes
#
#  index_automato_agents_account_settings_on_account_id  (account_id) UNIQUE
#
class AutomatoAgents::AccountSetting < ApplicationRecord
  # What a turn does once the monthly budget is exceeded (see AutomatoAgents::Budget): hand the
  # conversation to humans without calling the AI, answer with the cheaper model, or only alert.
  BUDGET_POLICIES = %w[handoff cheaper_model alert_only].freeze
  # Engines of the OpenRouter file-parser plugin that reads the PDFs customers send (see
  # AutomatoAgents::Media::Converter): native (the media model reads the file, cheapest),
  # mistral-ocr (OCR billed per page) and cloudflare-ai.
  PDF_ENGINES = %w[native mistral-ocr cloudflare-ai].freeze
  # Engines that read the PDFs of the knowledge base (AutomatoAgents::Knowledge::Extractor): the
  # text comes from the file-parser annotation, which native does not return.
  KNOWLEDGE_PDF_ENGINES = %w[mistral-ocr cloudflare-ai].freeze

  belongs_to :account

  validates :account_id, uniqueness: true
  validates :budget_policy, inclusion: { in: BUDGET_POLICIES }
  validates :usd_brl_rate, numericality: { greater_than: 0 }
  # nil: no budget
  validates :monthly_budget_brl, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  # The margin over the real cost of the AI calls, in percent, frozen into each usage entry when it is
  # recorded (AutomatoAgents::UsageEntry#assign_billing): a change applies to the next entries only.
  validates :spread_percent, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1000 }
  validates :default_model, :cheaper_model, :fallback_message, :budget_exceeded_message, :unsupported_input_message, presence: true
  # How long a turn waits for more messages of the customer (see AutomatoAgents::TurnScheduler).
  validates :debounce_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 60 }
  # How many public messages a turn sends whole, counting the ones it answers; older ones go
  # into the conversation summary (see AutomatoAgents::Chatwoot::ConversationHistory).
  validates :history_messages_limit, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 100 }
  # The media port (AutomatoAgents::Media::Converter): the model that turns audio, images and
  # PDFs into text, the PDF engine and the largest file it opens.
  validates :media_model, presence: true
  validates :pdf_engine, inclusion: { in: PDF_ENGINES }
  validates :media_max_file_mb, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 20 }
  # The knowledge base: the embedding model of its chunks (changing it reindexes the account
  # sources, see AutomatoAgents::Knowledge::ReindexJob), the engine that reads its PDFs and its
  # largest file.
  validates :embedding_model, presence: true
  validates :knowledge_pdf_engine, inclusion: { in: KNOWLEDGE_PDF_ENGINES }
  validates :knowledge_max_file_mb, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 20 }
  # The knowledge search of each turn (see AutomatoAgents::Knowledge::Search): how many chunks go
  # into the prompt, the cosine similarity below which a vector candidate is dropped, and what the
  # agent does when neither the agent configuration nor the chunks have the answer (see
  # AutomatoAgents::Agents::Builder).
  validates :knowledge_top_k, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 10 }
  validates :knowledge_min_similarity, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }
  validates :unknown_answer_guide, presence: true
  # Checked before the module is enabled, so the teams are never left enabled with their links
  # inactive. Disabling is not checked: it must always work.
  validate :teams_servable, if: -> { enabled? && will_save_change_to_enabled? }

  after_commit :provision_teams, if: :saved_change_to_enabled?, on: [:create, :update]
  after_commit :reindex_knowledge, if: :saved_change_to_embedding_model?, on: [:create, :update]

  def self.for(account)
    find_or_initialize_by(account_id: account.id)
  end

  private

  # The chunks of the account were embedded with another model, so its vectors no longer compare
  # with the ones of the questions.
  def reindex_knowledge
    AutomatoAgents::Knowledge::ReindexJob.perform_later(account_id)
  end

  def teams_servable
    AutomatoAgents::Team.where(account_id: account_id, enabled: true).includes(inboxes: :agent_bot_inbox).find_each do |team|
      team.serving_conflicts.each { |conflict| errors.add(:base, "#{team.name}: #{conflict}") }
    end
  end

  # Every team is provisioned even when another one fails, and the links of a team that fails
  # are made inactive (the safe state), so disabling the account never leaves an active link.
  # The first failure is raised once all teams are done; the others are logged.
  def provision_teams
    failures = []
    AutomatoAgents::Team.where(account_id: account_id).find_each do |team|
      AutomatoAgents::Teams::ProvisionService.new(team).perform
    rescue StandardError => e
      Rails.logger.error("[AutomatoAgents] provisioning team=#{team.id} failed: #{e.class}: #{e.message}")
      deactivate_links(team)
      failures << e
    end
    raise failures.first if failures.any?
  end

  def deactivate_links(team)
    team.agent_bot_inboxes.active.find_each { |link| link.update!(status: :inactive) }
  end
end
