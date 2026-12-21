require 'rails_helper'

RSpec.describe 'Super Admin automato agents knowledge sources', type: :request do
  let(:super_admin) { create(:super_admin) }
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account, name: 'Vendas') }

  def create_source(**attributes)
    post '/super_admin/automato_agents/knowledge_sources', params: { automato_agents_knowledge_source: attributes }
  end

  def upload(content, filename:, content_type:)
    Rack::Test::UploadedFile.new(StringIO.new(content), content_type, original_filename: filename)
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects every action without changing sources' do
      source = create(:automato_agents_knowledge_source, team: team)

      get '/super_admin/automato_agents/knowledge_sources'
      expect(response).to have_http_status(:redirect)

      create_source(team_id: team.id, kind: 'faq', title: 'Pergunta', answer: 'Resposta')
      expect(response).to have_http_status(:redirect)

      post "/super_admin/automato_agents/knowledge_sources/#{source.id}/reprocess"
      expect(response).to have_http_status(:redirect)

      delete "/super_admin/automato_agents/knowledge_sources/#{source.id}"
      expect(response).to have_http_status(:redirect)
      expect(AutomatoAgents::KnowledgeSource.pluck(:id)).to eq([source.id])
    end

    it 'redirects a signed-in agent too' do
      sign_in(create(:user, account: account, role: :administrator), scope: :user)

      get '/super_admin/automato_agents/knowledge_sources'

      expect(response).to have_http_status(:redirect)
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(super_admin, scope: :super_admin)
    end

    it 'lists the sources of a team and shows a source with its status and extracted text' do
      source = create(:automato_agents_knowledge_source, team: team, title: 'Vocês abrem sábado?')
      other = create(:automato_agents_knowledge_source, title: 'Pergunta de outra equipe')
      source.update!(status: 'ready', chunks_count: 3, embedding_model: 'openai/text-embedding-3-small',
                     extracted_text: "Pergunta: Vocês abrem sábado?\nResposta: #{'Sim. ' * 2_000}fim")

      get '/super_admin/automato_agents/knowledge_sources', params: { team_id: team.id }
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Vocês abrem sábado?', 'Ready')
      expect(response.body).not_to include(other.title)

      get "/super_admin/automato_agents/knowledge_sources/#{source.id}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('Vendas', 'openai/text-embedding-3-small', 'Reprocess', 'Resposta: Sim.')
      expect(response.body).not_to include('fim')
    end

    it 'lists the sources without reading their extracted text' do
      source = create(:automato_agents_knowledge_source, team: team, title: 'Manual')
      source.update!(status: 'ready', extracted_text: 'a' * 30_000)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
        get '/super_admin/automato_agents/knowledge_sources'
      end

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Manual')
      expect(queries.grep(/FROM "automato_agents_knowledge_sources"/).grep(/extracted_text|automato_agents_knowledge_sources"\.\*/)).to eq([])
    end

    it 'edits a source with a long extracted text' do
      source = create(:automato_agents_knowledge_source, team: team)
      source.update!(status: 'ready', extracted_text: 'a' * 30_000)

      patch "/super_admin/automato_agents/knowledge_sources/#{source.id}",
            params: { automato_agents_knowledge_source: { title: 'Vocês abrem domingo?' } }

      expect(response).to redirect_to("/super_admin/automato_agents/knowledge_sources/#{source.id}")
      expect(source.reload).to have_attributes(title: 'Vocês abrem domingo?', status: 'pending')
    end

    it 'rejects a file in a FAQ on the form' do
      create_source(team_id: team.id, kind: 'faq', title: 'Pergunta', answer: 'Resposta',
                    file: upload('texto', filename: 'faq.txt', content_type: 'text/plain'))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(AutomatoAgents::KnowledgeSource.count).to eq(0)
    end

    it 'links the team page to its knowledge base' do
      get "/super_admin/automato_agents/teams/#{team.id}"

      expect(response.body).to include("/super_admin/automato_agents/knowledge_sources?team_id=#{team.id}")
    end

    it 'offers the new form with the team picked' do
      get '/super_admin/automato_agents/knowledge_sources/new', params: { team_id: team.id }

      expect(response).to have_http_status(:success)
      expect(response.body).to include('Vendas', 'type="file"', '.pdf,.docx,.xlsx,.txt,.csv')
    end

    it 'creates a FAQ in the team account and enqueues its ingestion' do
      expect do
        create_source(team_id: team.id, kind: 'faq', title: 'Vocês abrem sábado?', answer: 'Sim, das 9h às 13h.')
      end.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob)

      source = AutomatoAgents::KnowledgeSource.sole
      expect(response).to redirect_to("/super_admin/automato_agents/knowledge_sources/#{source.id}")
      expect(source).to have_attributes(account_id: account.id, team_id: team.id, kind: 'faq', status: 'pending')
    end

    it 'rejects a FAQ without answer on the form' do
      create_source(team_id: team.id, kind: 'faq', title: 'Vocês abrem sábado?', answer: '')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(AutomatoAgents::KnowledgeSource.count).to eq(0)
    end

    it 'uploads a file and enqueues its ingestion' do
      file = upload("Serviço;Preço\nLimpeza;180", filename: 'precos.csv', content_type: 'text/csv')

      expect { create_source(team_id: team.id, kind: 'file', title: 'Preços', file: file) }
        .to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob)

      source = AutomatoAgents::KnowledgeSource.sole
      expect(source.file.filename.to_s).to eq('precos.csv')
      expect(source.file.blob.open(&:read).force_encoding(Encoding::UTF_8)).to eq("Serviço;Preço\nLimpeza;180")

      get "/super_admin/automato_agents/knowledge_sources/#{source.id}/edit"
      expect(response).to have_http_status(:success)
      expect(response.body).to include('precos.csv')
    end

    it 'rejects an unsupported file on the form' do
      create_source(team_id: team.id, kind: 'file', title: 'Foto', file: upload('jpeg', filename: 'foto.jpg', content_type: 'image/jpeg'))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('must be a PDF, DOCX, XLSX, TXT or CSV file')
      expect(AutomatoAgents::KnowledgeSource.count).to eq(0)
    end

    it 'keeps the file when the source is edited without a new one' do
      source = create(:automato_agents_knowledge_source, :file, team: team, filename: 'precos.txt')

      expect do
        patch "/super_admin/automato_agents/knowledge_sources/#{source.id}", params: { automato_agents_knowledge_source: { title: 'Preços 2027' } }
      end.to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob).with(source.id)

      expect(source.reload).to have_attributes(title: 'Preços 2027', status: 'pending')
      expect(source.file.filename.to_s).to eq('precos.txt')
    end

    it 'reprocesses a source' do
      source = create(:automato_agents_knowledge_source, team: team)
      source.update!(status: 'failed', error_message: 'RubyLLM::ServerError: down')

      expect { post "/super_admin/automato_agents/knowledge_sources/#{source.id}/reprocess" }
        .to have_enqueued_job(AutomatoAgents::Knowledge::IngestJob).with(source.id)

      expect(response).to redirect_to("/super_admin/automato_agents/knowledge_sources/#{source.id}")
      expect(source.reload.status).to eq('pending')
    end

    it 'deletes a source with its chunks and file' do
      source = create(:automato_agents_knowledge_source, :file, team: team)
      AutomatoAgents::KnowledgeChunk.create!(account: account, team: team, knowledge_source: source, position: 0, content: 'Trecho')

      delete "/super_admin/automato_agents/knowledge_sources/#{source.id}"

      expect(response).to have_http_status(:redirect)
      expect(AutomatoAgents::KnowledgeSource.count).to eq(0)
      expect(AutomatoAgents::KnowledgeChunk.count).to eq(0)
      expect(ActiveStorage::Attachment.where(record_type: 'AutomatoAgents::KnowledgeSource').count).to eq(0)
    end
  end
end
