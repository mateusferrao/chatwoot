require 'rails_helper'

RSpec.describe AutomatoAgents::KnowledgeSource do
  include ActiveJob::TestHelper

  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }

  def file_source(content: 'Tabela de preços', filename: 'precos.txt', content_type: 'text/plain')
    build(:automato_agents_knowledge_source, :file, team: team, content: content, filename: filename, content_type: content_type)
  end

  describe 'validations' do
    it 'takes the account of its team' do
      source = create(:automato_agents_knowledge_source, team: team)

      expect(source).to have_attributes(account_id: account.id, status: 'pending', chunks_count: 0)
    end

    it 'rejects a team of another account' do
      source = build(:automato_agents_knowledge_source, team: team, account: create(:account))

      expect(source).not_to be_valid
      expect(source.errors.details[:team]).to include(error: :other_account)
    end

    it 'requires a kind it knows, a title and, in a FAQ, an answer' do
      source = build(:automato_agents_knowledge_source, team: team, kind: 'faq', title: '', answer: '')
      expect(source).not_to be_valid
      expect(source.errors.attribute_names).to include(:title, :answer)

      expect(build(:automato_agents_knowledge_source, team: team, kind: 'site')).not_to be_valid
    end

    it 'requires a file in a file source' do
      source = build(:automato_agents_knowledge_source, team: team, kind: 'file', answer: nil)

      expect(source).not_to be_valid
      expect(source.errors.details[:file]).to include(error: :blank)
    end

    it 'takes PDF, DOCX, XLSX, TXT and CSV files, by content type or extension' do
      supported = [
        ['manual.pdf', 'application/pdf'],
        ['contrato.docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'],
        ['precos.xlsx', 'application/zip'],
        ['faq.txt', 'text/plain'],
        ['lista.csv', 'application/octet-stream']
      ]

      expect(supported.map { |filename, content_type| file_source(filename: filename, content_type: content_type) }).to all(be_valid)
    end

    it 'rejects other files' do
      ['foto.jpg', 'contrato.doc'].zip(['image/jpeg', 'application/msword']).each do |filename, content_type|
        source = file_source(filename: filename, content_type: content_type)

        expect(source).not_to be_valid
        expect(source.errors.details[:file]).to include(error: :unsupported_type)
      end
    end

    it 'rejects a file over the account limit' do
      create(:automato_agents_account_setting, account: account, knowledge_max_file_mb: 1)

      source = file_source(content: 'a' * (1.megabyte + 1))

      expect(source).not_to be_valid
      expect(source.errors.details[:file]).to include(error: :too_large, max_mb: 1)
      expect(file_source(content: 'a' * 1.megabyte)).to be_valid
    end

    it 'rejects a file in a FAQ' do
      source = build(:automato_agents_knowledge_source, team: team, kind: 'faq')
      source.file.attach(io: StringIO.new('texto'), filename: 'faq.txt', content_type: 'text/plain')

      expect(source).not_to be_valid
      expect(source.errors.details[:file]).to include(error: :not_allowed_in_faq)
    end

    it 'keeps an extracted text of up to MAX_SOURCE_CHARS, beyond the 20,000 characters of other text columns' do
      source = create(:automato_agents_knowledge_source, team: team)
      max_chars = AutomatoAgents::Knowledge::Extractor::MAX_SOURCE_CHARS

      expect(source.update(status: 'ready', extracted_text: 'a' * 30_000)).to be(true)
      expect(source.update(title: 'Nova pergunta?')).to be(true)
      source.extracted_text = 'a' * (max_chars + 1)
      expect(source).not_to be_valid
      expect(source.errors.attribute_names).to eq([:extracted_text])
    end

    it 'keeps FAQ answers at the 20,000 characters of the text columns' do
      expect(build(:automato_agents_knowledge_source, team: team, answer: 'a' * 20_000)).to be_valid
      expect(build(:automato_agents_knowledge_source, team: team, answer: 'a' * 20_001)).not_to be_valid
    end

    it 'keeps an ingested source valid when the account limit is lowered later' do
      source = file_source(content: 'a' * 2.megabytes).tap(&:save!)
      create(:automato_agents_account_setting, account: account, knowledge_max_file_mb: 1)

      expect(source.reload.update(status: 'ready')).to be(true)
    end
  end

  describe 'ingestion' do
    it 'is enqueued when the source is created' do
      expect { create(:automato_agents_knowledge_source, team: team) }.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob)
    end

    it 'is enqueued again, as pending, when the title, the answer or the file changes' do
      source = file_source.tap(&:save!)
      source.update!(status: 'ready')

      expect { source.update!(title: 'Preços 2027') }.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob).with(source.id)
      expect(source.reload.status).to eq('pending')

      source.update!(status: 'ready')
      expect do
        source.file.attach(io: StringIO.new('Tabela nova'), filename: 'precos.txt', content_type: 'text/plain')
      end.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob).with(source.id)
      expect(source.reload.status).to eq('pending')
    end

    it 'is not enqueued by other changes' do
      source = create(:automato_agents_knowledge_source, team: team)

      expect { source.update!(status: 'ready', chunks_count: 3) }.not_to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob)
    end

    it 'runs once the file is uploaded' do
      stub_request(:post, 'https://openrouter.ai/api/v1/embeddings').to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { object: 'list', model: 'openai/text-embedding-3-small', data: [{ object: 'embedding', index: 0, embedding: Array.new(1536, 0.1) }],
                usage: { prompt_tokens: 5, total_tokens: 5, cost: 0.0000001 } }.to_json
      )

      source = with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') do
        perform_enqueued_jobs { file_source(content: 'Limpeza de pele: R$ 180').tap(&:save!) }
      end

      expect(source.reload).to have_attributes(status: 'ready', chunks_count: 1, extracted_text: 'Limpeza de pele: R$ 180')
    end

    it 'reprocesses on request, also a source with a long extracted text' do
      source = create(:automato_agents_knowledge_source, team: team)
      source.update!(status: 'ready', extracted_text: 'a' * 30_000)

      expect { source.reprocess! }.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob).with(source.id)
      expect(source.reload.status).to eq('pending')
    end
  end

  describe 'destroying' do
    it 'deletes its chunks' do
      source = create(:automato_agents_knowledge_source, team: team)
      AutomatoAgents::KnowledgeChunk.create!(account: account, team: team, knowledge_source: source, position: 0, content: 'Trecho')

      source.destroy!

      expect(AutomatoAgents::KnowledgeChunk.count).to eq(0)
    end

    it 'goes with a destroyed team, but not with a team that ran' do
      source = create(:automato_agents_knowledge_source, team: team)
      team.destroy!
      expect(described_class.exists?(source.id)).to be(false)

      ran = create(:automato_agents_team, account: account)
      kept = create(:automato_agents_knowledge_source, team: ran)
      AutomatoAgents::Run.create!(account: account, team: ran, conversation: create(:conversation, account: account), status: 'succeeded')
      expect(ran.destroy).to be(false)
      expect(described_class.exists?(kept.id)).to be(true)
    end
  end
end
