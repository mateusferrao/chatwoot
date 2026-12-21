require 'rails_helper'

RSpec.describe AutomatoAgents::AccountSetting do
  let(:account) { create(:account) }

  describe '.for' do
    it 'returns an unsaved, disabled record with the defaults when none exists' do
      setting = described_class.for(account)

      expect(setting).to be_new_record
      expect(setting.account_id).to eq(account.id)
      expect(setting.enabled).to be(false)
      expect(setting.default_model).to eq('google/gemini-3.1-flash-lite')
      expect(setting.fallback_message).to eq('Desculpe, tive um problema por aqui. Vou te passar para alguém da nossa equipe.')
    end

    it 'has no budget and the budget defaults' do
      setting = described_class.for(account)

      expect(setting).to have_attributes(
        monthly_budget_brl: nil,
        usd_brl_rate: BigDecimal('5.5'),
        budget_policy: 'handoff',
        cheaper_model: 'google/gemini-2.5-flash-lite',
        budget_exceeded_message: 'No momento vou te passar para alguém da nossa equipe, que já vai te responder.'
      )
    end

    it 'returns the existing record when present' do
      existing = create(:automato_agents_account_setting, account: account, enabled: true)

      expect(described_class.for(account)).to eq(existing)
    end
  end

  describe 'uniqueness' do
    it 'rejects a second setting for the same account in validation' do
      create(:automato_agents_account_setting, account: account)

      duplicate = build(:automato_agents_account_setting, account: account)

      expect(duplicate).not_to be_valid
    end

    it 'rejects a second setting for the same account in the database' do
      create(:automato_agents_account_setting, account: account)

      duplicate = build(:automato_agents_account_setting, account: account)

      expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe 'spread' do
    let(:setting) { build(:automato_agents_account_setting, account: account) }

    it 'has no spread by default' do
      expect(described_class.for(account).spread_percent).to eq(0)
    end

    it 'accepts a spread from 0 to 1000 percent' do
      [0, 0.01, 35.5, 1000].each do |percent|
        setting.spread_percent = percent

        expect(setting).to be_valid, "#{percent}: #{setting.errors.full_messages.to_sentence}"
      end
    end

    it 'rejects a negative spread, one above 1000 percent and a blank one' do
      [-0.01, 1000.01, nil, 'abc'].each do |percent|
        setting.spread_percent = percent

        expect(setting).not_to be_valid
        expect(setting.errors[:spread_percent]).to be_present
      end
    end
  end

  describe 'budget validations' do
    let(:setting) { build(:automato_agents_account_setting, account: account) }

    it 'accepts each budget policy' do
      %w[handoff cheaper_model alert_only].each do |policy|
        setting.budget_policy = policy

        expect(setting).to be_valid
      end
    end

    it 'rejects an unknown budget policy' do
      setting.budget_policy = 'block'

      expect(setting).not_to be_valid
      expect(setting.errors[:budget_policy]).to be_present
    end

    it 'requires a positive dollar rate' do
      [0, -1, nil].each do |rate|
        setting.usd_brl_rate = rate

        expect(setting).not_to be_valid
        expect(setting.errors[:usd_brl_rate]).to be_present
      end
    end

    it 'accepts no budget, a zero budget and a positive budget' do
      [nil, 0, 150.5].each do |amount|
        setting.monthly_budget_brl = amount

        expect(setting).to be_valid
      end
    end

    it 'rejects a negative budget' do
      setting.monthly_budget_brl = -0.01

      expect(setting).not_to be_valid
      expect(setting.errors[:monthly_budget_brl]).to be_present
    end
  end

  describe 'debounce' do
    let(:setting) { build(:automato_agents_account_setting, account: account) }

    it 'waits 8 seconds by default' do
      expect(described_class.for(account).debounce_seconds).to eq(8)
    end

    it 'accepts whole seconds from 1 to 60' do
      [1, 60].each do |seconds|
        setting.debounce_seconds = seconds

        expect(setting).to be_valid
      end
    end

    it 'rejects values outside 1 to 60, fractions and blanks' do
      [0, 61, 1.5, 'abc', nil].each do |seconds|
        setting.debounce_seconds = seconds

        expect(setting).not_to be_valid
        expect(setting.errors[:debounce_seconds]).to be_present
      end
    end
  end

  describe 'history messages limit' do
    let(:setting) { build(:automato_agents_account_setting, account: account) }

    it 'sends 20 messages by default' do
      expect(described_class.for(account).history_messages_limit).to eq(20)
    end

    it 'accepts whole numbers from 1 to 100' do
      [1, 100].each do |limit|
        setting.history_messages_limit = limit

        expect(setting).to be_valid
      end
    end

    it 'rejects values outside 1 to 100, fractions and blanks' do
      [0, 101, 2.5, 'abc', nil].each do |limit|
        setting.history_messages_limit = limit

        expect(setting).not_to be_valid
        expect(setting.errors[:history_messages_limit]).to be_present
      end
    end
  end

  describe 'media' do
    let(:setting) { build(:automato_agents_account_setting, account: account) }

    it 'uses the recommended media model, the native PDF engine and 15 MB by default' do
      expect(described_class.for(account)).to have_attributes(media_model: 'google/gemini-2.5-flash-lite', pdf_engine: 'native',
                                                              media_max_file_mb: 15)
    end

    it 'requires a media model' do
      setting.media_model = ''

      expect(setting).not_to be_valid
      expect(setting.errors[:media_model]).to be_present
    end

    it 'accepts each PDF engine and rejects others' do
      %w[native mistral-ocr cloudflare-ai].each do |engine|
        setting.pdf_engine = engine
        expect(setting).to be_valid
      end

      setting.pdf_engine = 'tesseract'
      expect(setting).not_to be_valid
      expect(setting.errors[:pdf_engine]).to be_present
    end

    it 'accepts a file limit of whole megabytes from 1 to 20' do
      [1, 20].each do |megabytes|
        setting.media_max_file_mb = megabytes
        expect(setting).to be_valid
      end

      [0, 21, 2.5, 'abc', nil].each do |megabytes|
        setting.media_max_file_mb = megabytes
        expect(setting).not_to be_valid
        expect(setting.errors[:media_max_file_mb]).to be_present
      end
    end
  end

  describe 'knowledge base' do
    let(:setting) { create(:automato_agents_account_setting, account: account) }

    it 'embeds with text-embedding-3-small, reads PDFs with the Mistral OCR and takes files up to 20 MB by default' do
      expect(described_class.for(account)).to have_attributes(embedding_model: 'openai/text-embedding-3-small',
                                                              knowledge_pdf_engine: 'mistral-ocr', knowledge_max_file_mb: 20)
    end

    it 'requires an embedding model' do
      setting.embedding_model = ''

      expect(setting).not_to be_valid
    end

    it 'reads PDFs only with the engines that return the text, never native' do
      %w[mistral-ocr cloudflare-ai].each do |engine|
        setting.knowledge_pdf_engine = engine
        expect(setting).to be_valid
      end

      setting.knowledge_pdf_engine = 'native'
      expect(setting).not_to be_valid
    end

    it 'accepts a file limit of whole megabytes from 1 to 20' do
      [1, 20].each do |value|
        setting.knowledge_max_file_mb = value
        expect(setting).to be_valid
      end

      [0, 21, 2.5, nil].each do |value|
        setting.knowledge_max_file_mb = value
        expect(setting).not_to be_valid
      end
    end

    it 'reindexes the account knowledge base when the embedding model changes' do
      setting

      expect { setting.update!(embedding_model: 'openai/text-embedding-3-large') }
        .to have_enqueued_job(AutomatoAgents::Knowledge::ReindexJob).with(account.id)
      expect { setting.update!(default_model: 'openai/gpt-5-mini') }.not_to have_enqueued_job(AutomatoAgents::Knowledge::ReindexJob)
    end

    it 'reindexes when a new setting picks another embedding model, not the default one' do
      expect { create(:automato_agents_account_setting, account: account) }.not_to have_enqueued_job(AutomatoAgents::Knowledge::ReindexJob)
      expect { create(:automato_agents_account_setting, embedding_model: 'openai/text-embedding-3-large') }
        .to have_enqueued_job(AutomatoAgents::Knowledge::ReindexJob)
    end
  end

  describe 'knowledge search' do
    let(:setting) { create(:automato_agents_account_setting, account: account) }

    it 'uses 5 chunks, a 0.3 cosine similarity and a guide that promises no callback by default' do
      expect(described_class.for(account)).to have_attributes(
        knowledge_top_k: 5, knowledge_min_similarity: BigDecimal('0.3'),
        unknown_answer_guide: 'Diga que não tem essa informação e siga entendendo a necessidade do cliente.'
      )
    end

    it 'accepts from 1 to 10 whole chunks' do
      [1, 10].each do |value|
        setting.knowledge_top_k = value
        expect(setting).to be_valid
      end

      [0, 11, 2.5, nil].each do |value|
        setting.knowledge_top_k = value
        expect(setting).not_to be_valid
      end
    end

    it 'accepts a minimum similarity from 0 to 1' do
      %w[0 0.45 1].each do |value|
        setting.knowledge_min_similarity = value
        expect(setting).to be_valid
      end

      ['-0.1', '1.01', '', 'alta'].each do |value|
        setting.knowledge_min_similarity = value
        expect(setting).not_to be_valid
      end
    end

    it 'requires the unknown answer guide' do
      setting.unknown_answer_guide = ' '

      expect(setting).not_to be_valid
      expect(setting.errors.attribute_names).to eq([:unknown_answer_guide])
    end
  end

  describe 'account deletion' do
    it 'removes the setting when the account is destroyed' do
      create(:automato_agents_account_setting, account: account)

      expect { account.destroy! }.to change(described_class, :count).by(-1)
    end
  end

  describe 'AutomatoAgents.enabled_for?' do
    it 'is false without a setting' do
      expect(AutomatoAgents.enabled_for?(account)).to be(false)
    end

    it 'is false when disabled' do
      create(:automato_agents_account_setting, account: account, enabled: false)

      expect(AutomatoAgents.enabled_for?(account)).to be(false)
    end

    it 'is true when enabled' do
      create(:automato_agents_account_setting, account: account, enabled: true)

      expect(AutomatoAgents.enabled_for?(account)).to be(true)
    end
  end

  describe 'syncing teams' do
    let(:team) { create(:automato_agents_team, account: account, enabled: true) }
    let(:inbox) { create(:inbox, account: account) }

    before do
      create(:automato_agents_team_inbox, team: team, inbox: inbox)
    end

    it 'activates the team links when the account is enabled and deactivates them when disabled' do
      setting = create(:automato_agents_account_setting, account: account, enabled: true)
      expect(AgentBotInbox.find_by(inbox_id: inbox.id)).to be_active

      setting.update!(enabled: false)

      expect(AgentBotInbox.find_by(inbox_id: inbox.id)).to be_inactive
    end

    it 'is not enabled while an enabled team cannot serve one of its inboxes' do
      create(:agent_bot_inbox, inbox: inbox, agent_bot: create(:agent_bot, account: account), account: account)
      setting = build(:automato_agents_account_setting, account: account, enabled: true)

      expect(setting.save).to be(false)

      expect(setting.errors[:base]).to include("#{team.name}: The inbox '#{inbox.name}' is already linked to another bot. " \
                                               'Remove that link before adding the inbox to an agent team.')
      expect(AutomatoAgents.enabled_for?(account)).to be(false)
    end

    it 'is not enabled while Dialogflow answers an inbox of an enabled team' do
      create(:integrations_hook, :dialogflow, account: account, inbox: inbox)
      setting = build(:automato_agents_account_setting, account: account, enabled: true)

      expect(setting.save).to be(false)

      expect(setting.errors[:base]).to include("#{team.name}: #{inbox.name}: Disconnect Dialogflow before connecting Agent Bot")
      expect(AutomatoAgents.enabled_for?(account)).to be(false)
    end

    it 'ignores the conflicts of disabled teams' do
      team.update!(enabled: false)
      create(:agent_bot_inbox, inbox: inbox, agent_bot: create(:agent_bot, account: account), account: account)

      expect(build(:automato_agents_account_setting, account: account, enabled: true)).to be_valid
    end

    it 'deactivates every team when disabled, even the one that fails, and raises that failure' do
      other_team = create(:automato_agents_team, account: account, enabled: true)
      other_inbox = create(:inbox, account: account)
      create(:automato_agents_team_inbox, team: other_team, inbox: other_inbox)
      setting = create(:automato_agents_account_setting, account: account, enabled: true)
      expect([inbox, other_inbox].map { |item| item.reload.agent_bot_inbox }).to all(be_active)

      allow(AutomatoAgents::Teams::ProvisionService).to receive(:new).and_wrap_original do |original, provisioned_team|
        raise ActiveRecord::RecordInvalid, provisioned_team if provisioned_team.id == team.id

        original.call(provisioned_team)
      end

      expect { setting.update!(enabled: false) }.to raise_error(ActiveRecord::RecordInvalid)

      expect(other_inbox.reload.agent_bot_inbox).to be_inactive
      expect(inbox.reload.agent_bot_inbox).to be_inactive
      expect(setting.reload.enabled).to be(false)
    end
  end

  describe 'required texts and models' do
    it 'requires the models and the customer messages' do
      setting = build(:automato_agents_account_setting, account: account, default_model: '', cheaper_model: ' ',
                                                        fallback_message: nil, budget_exceeded_message: '')

      expect(setting).not_to be_valid
      expect(setting.errors.attribute_names).to include(:default_model, :cheaper_model, :fallback_message, :budget_exceeded_message)
    end
  end
end
