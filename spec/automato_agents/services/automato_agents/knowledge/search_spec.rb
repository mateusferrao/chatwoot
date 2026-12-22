require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::Search do
  subject(:search) { described_class.new(run: run, setting: setting) }

  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:run) do
    AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', trigger_message_id: 1,
                                started_at: Time.current)
  end
  let(:setting) { create(:automato_agents_account_setting, account: account) }
  let(:embeddings_url) { 'https://openrouter.ai/api/v1/embeddings' }
  let(:model) { 'openai/text-embedding-3-small' }
  let(:source) { ready_source(team, 'Políticas') }
  # the query vector the embeddings stub answers with: the first axis
  let(:query_vector) { vector(1.0, 0.0) }

  before { stub_embeddings }

  # A unit vector in the plane of the first two axes: its cosine similarity to the query vector is
  # the first value.
  def vector(first, second)
    [first, second] + Array.new(1534, 0.0)
  end

  def ready_source(owner, title, status: 'ready')
    created = create(:automato_agents_knowledge_source, team: owner, title: title)
    created.update!(status: status)
    created
  end

  def chunk(content, embedding: vector(0.0, 1.0), of: source, embedding_model: model, position: 0)
    AutomatoAgents::KnowledgeChunk.create!(account: of.account, team: of.team, knowledge_source: of, position: position, content: content,
                                           embedding: embedding, embedding_model: embedding_model)
  end

  # Answers each input with its vector in query_vectors (query_vector when not listed).
  def stub_embeddings(status: 200, query_vectors: {})
    stub_request(:post, embeddings_url).to_return do |request|
      inputs = JSON.parse(request.body)['input']
      data = inputs.each_with_index.map do |input, index|
        { object: 'embedding', index: index, embedding: query_vectors.fetch(input, query_vector) }
      end
      {
        status: status, headers: { 'Content-Type' => 'application/json' },
        body: if status == 200
                { object: 'list', model: model, data: data, usage: { prompt_tokens: 9, total_tokens: 9, cost: 0.00000018 } }.to_json
              else
                { error: { message: 'upstream down' } }.to_json
              end
      }
    end
  end

  def find(text, material: nil, previous_text: nil)
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') do
      search.chunks_for(text, material: material, previous_text: previous_text)
    end
  end

  def search_step
    run.steps.where(kind: 'knowledge_search').sole
  end

  def embedding_inputs
    WebMock::RequestRegistry.instance.requested_signatures.hash.keys
                            .select { |request| request.uri == WebMock::Util::URI.normalize_uri(embeddings_url) }
                            .map { |request| JSON.parse(request.body)['input'] }
  end

  describe 'by meaning (vector)' do
    it 'finds the chunks of the team embedded with the account model, the closest first' do
      exact = chunk('Atendemos de segunda a sexta.', embedding: vector(1.0, 0.0))
      close = chunk('Sábado só com agendamento.', embedding: vector(0.6, 0.8))
      chunk('Outra equipe', embedding: vector(1.0, 0.0), of: ready_source(create(:automato_agents_team, account: account), 'Outra'))
      chunk('Modelo antigo', embedding: vector(1.0, 0.0), embedding_model: 'openai/text-embedding-3-large')

      expect(find('horários')).to eq([exact, close])
    end

    it 'drops the candidates below the account minimum similarity' do
      kept = chunk('Atendemos de segunda a sexta.', embedding: vector(0.35, Math.sqrt(1 - (0.35**2))))
      chunk('Estacionamento conveniado.', embedding: vector(0.25, Math.sqrt(1 - (0.25**2))))

      expect(find('horários')).to eq([kept])

      setting.update!(knowledge_min_similarity: 0.4)
      expect(find('horários')).to eq([])
    end
  end

  describe 'by words (full text in Portuguese)' do
    it 'finds a chunk whose words match the stemmed query, even with a distant vector, only in the team' do
      matching = chunk('O prazo para cancelamentos é de 7 dias após a compra.')
      chunk('O prazo para cancelamentos é de 30 dias.', of: ready_source(create(:automato_agents_team, account: account), 'Outra'))

      expect(find('Qual é o prazo do cancelamento?')).to eq([matching])
      expect(search_step.output['chunks'].sole).to include('chunk_id' => matching.id, 'similarity' => nil, 'fts_rank' => be > 0)
    end
  end

  describe 'fusion' do
    it 'ranks by reciprocal rank fusion (k=60), so a chunk found both ways comes first' do
      vector_only = chunk('Horário de atendimento: das 9h às 18h.', embedding: vector(0.9, Math.sqrt(1 - 0.81)))
      both = chunk('O reembolso sai em até 7 dias úteis.', embedding: vector(0.8, 0.6))

      expect(find('reembolso')).to eq([both, vector_only])

      scores = search_step.output['chunks'].to_h { |hit| [hit['chunk_id'], hit['score']] }
      expect(scores[both.id]).to be_within(1e-9).of((1.0 / 62) + (1.0 / 61))
      expect(scores[vector_only.id]).to be_within(1e-9).of(1.0 / 61)
    end

    it 'returns at most the account top-k chunks' do
      setting.update!(knowledge_top_k: 2)
      chunks = Array.new(4) { |index| chunk("Item #{index}", embedding: vector(1.0 - (index * 0.1), Math.sqrt(1 - ((1.0 - (index * 0.1))**2)))) }

      expect(find('trecho')).to eq(chunks.first(2))
    end
  end

  describe 'when it searches' do
    it 'neither searches nor pays an embedding for a team without chunks, even with sources' do
      ready_source(team, 'Na fila', status: 'pending')
      ready_source(team, 'Pronta sem trechos')
      chunk('Trecho de outra equipe', embedding: vector(1.0, 0.0), of: ready_source(create(:automato_agents_team, account: account), 'Outra'))

      expect(find('trecho')).to eq([])
      expect(a_request(:post, embeddings_url)).not_to have_been_made
      expect(run.steps).to be_empty
      expect(AutomatoAgents::UsageEntry.count).to eq(0)
    end

    it 'keeps searching the chunks of a source being reprocessed' do
      kept = chunk('Trecho antigo', embedding: vector(1.0, 0.0))
      source.reprocess!

      expect(source.reload.status).to eq('pending')
      expect(find('horários')).to eq([kept])

      source.update!(status: 'processing')
      expect(find('horários')).to eq([kept])
    end

    it 'searches the old chunks of a source whose reprocessing failed' do
      kept = chunk('O reembolso sai em até 7 dias úteis.')
      source.update!(status: 'failed', error_message: 'RubyLLM::ServerError: down')

      expect(find('reembolso')).to eq([kept])
    end

    it 'does not search a turn without words (a sticker) and without a previous message' do
      chunk('Trecho', embedding: vector(1.0, 0.0))

      expect(find(' ', previous_text: nil)).to eq([])
      expect(a_request(:post, embeddings_url)).not_to have_been_made
      expect(run.steps).to be_empty
    end
  end

  describe 'the query' do
    it 'searches a short message alone and after the previous customer message, for context' do
      chunk('Plano anual: R$ 1.200.')

      find('e quanto custa?', previous_text: 'Quero saber do plano anual')

      expect(embedding_inputs).to eq([['e quanto custa?', 'Quero saber do plano anual e quanto custa?']])
      expect(search_step.input).to include('query' => 'e quanto custa?', 'context_query' => 'Quero saber do plano anual e quanto custa?')
    end

    it 'keeps a short follow-up on a new subject from being pulled back to the previous one' do
      stub_embeddings(query_vectors: {
                        'e quais categorias a triagem usa?' => vector(1.0, 0.0),
                        'A IA pode prometer reembolso? e quais categorias a triagem usa?' => vector(0.0, 1.0)
                      })
      setting.update!(knowledge_top_k: 1)
      categories = chunk('Categorias: acesso, financeiro, cancelamento.', embedding: vector(1.0, 0.0))
      chunk('A IA não promete reembolso.', embedding: vector(0.0, 1.0))

      found = find('e quais categorias a triagem usa?', previous_text: 'A IA pode prometer reembolso?')

      expect(found).to eq([categories])
    end

    it 'leaves a longer message alone and caps the query, keeping the end of the previous message' do
      chunk('Plano anual: R$ 1.200.')
      question = 'Queria saber quanto custa o plano anual de vocês'

      find(question, previous_text: 'Oi')
      find('quanto custa?', previous_text: "#{'a' * 3_000} plano anual")
      find("#{'texto colado ' * 300}Qual o prazo do reembolso?")

      expect(embedding_inputs).to eq(
        [[question], ['quanto custa?', "#{'a' * 1_974} plano anual quanto custa?"],
         ["#{('texto colado ' * 300).last(1_974)}Qual o prazo do reembolso?"]]
      )
    end

    it 'searches what the customer said about an attachment alone and after it, and by words only what they said' do
      stub_embeddings(query_vectors: { 'A IA consegue informar isso?' => vector(0.0, 1.0) })
      setting.update!(knowledge_top_k: 1)
      answer = chunk('A IA responde dúvidas com o material da empresa.', embedding: vector(0.0, 1.0))
      chunk('Horário de atendimento: segunda a sexta.', embedding: vector(1.0, 0.0))

      found = find('A IA consegue informar isso?', material: 'Horário de atendimento: segunda a sexta', previous_text: 'Oi')

      expect(found).to eq([answer])
      expect(embedding_inputs).to eq([['A IA consegue informar isso?', 'Horário de atendimento: segunda a sexta A IA consegue informar isso?']])
      expect(search_step.input).to include('query' => 'A IA consegue informar isso?',
                                           'context_query' => 'Horário de atendimento: segunda a sexta A IA consegue informar isso?')
    end

    it 'searches material sent without a word by itself' do
      chunk('Plano anual: R$ 1.200.')

      find('', material: 'Tabela de preços da clínica', previous_text: 'Oi')

      expect(embedding_inputs).to eq([['Tabela de preços da clínica']])
    end

    it 'searches a sticker-only turn (no words) with the previous customer message' do
      chunk('Plano anual: R$ 1.200.')

      find('', previous_text: 'Quero saber do plano anual')

      expect(embedding_inputs).to eq([['Quero saber do plano anual']])
    end
  end

  describe 'the trace' do
    it 'records the query embedding in the ledger with the team, the conversation and the run' do
      chunk('Plano anual: R$ 1.200.')

      find('plano anual')

      expect(AutomatoAgents::UsageEntry.sole).to have_attributes(
        kind: 'embedding', model: model, account_id: account.id, team_id: team.id, conversation_id: conversation.id, run_id: run.id,
        cost_source: 'reported', cost_usd: BigDecimal('0.00000018'), input_tokens: 9
      )
    end

    it 'records a knowledge_search step with the query, the chunks used, their scores, the candidates, the cost and the time' do
      found = chunk('Plano anual: R$ 1.200 à vista.', embedding: vector(0.8, 0.6), position: 3)
      chunk('Sem relação.', embedding: vector(0.1, Math.sqrt(0.99)))

      find('plano anual')

      step = search_step
      expect(step).to have_attributes(name: 'hybrid', cost_usd: BigDecimal('0.00000018'), duration_ms: be >= 0)
      expect(step.input).to eq('query' => 'plano anual', 'candidates' => { 'vector' => 1, 'full_text' => 1 })
      expect(step.output['chunks'].sole).to include(
        'rank' => 1, 'chunk_id' => found.id, 'source_id' => source.id, 'source_title' => 'Políticas', 'position' => 3,
        'similarity' => be_within(1e-6).of(0.8), 'fts_rank' => be > 0, 'score' => be_within(1e-9).of(2.0 / 61)
      )
      expect(step.output).not_to have_key('embedding_error')
    end
  end

  describe 'when the query embedding fails' do
    it 'searches only by words and records the error, without failing' do
      stub_embeddings(status: 500)
      allow(ChatwootExceptionTracker).to receive(:new).and_call_original
      found = chunk('O reembolso sai em até 7 dias úteis.', embedding: vector(1.0, 0.0))

      expect(find('reembolso')).to eq([found])

      step = search_step
      expect(step).to have_attributes(name: 'full_text', cost_usd: nil)
      expect(step.input['candidates']).to eq('vector' => 0, 'full_text' => 1)
      expect(step.output['embedding_error']).to start_with('RubyLLM::ServerError')
      expect(AutomatoAgents::UsageEntry.count).to eq(0)
      expect(ChatwootExceptionTracker).to have_received(:new).with(an_instance_of(RubyLLM::ServerError), account: account)
    end

    it 'also falls back on a network timeout' do
      stub_request(:post, embeddings_url).to_timeout
      found = chunk('O reembolso sai em até 7 dias úteis.')

      expect(find('reembolso')).to eq([found])
      expect(search_step.output['embedding_error']).to start_with('Faraday::')
    end

    it 'falls back on any failure of the provider call, such as a 200 with an error body' do
      stub_request(:post, embeddings_url).to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' }, body: { error: { code: 502, message: 'upstream' } }.to_json
      )
      found = chunk('O reembolso sai em até 7 dias úteis.')

      expect(find('reembolso')).to eq([found])
      expect(search_step).to have_attributes(name: 'full_text')
      expect(search_step.output['embedding_error']).to be_present
    end

    it 'falls back on vectors of the wrong size, after recording the paid call' do
      stub_request(:post, embeddings_url).to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { object: 'list', model: model, data: [{ object: 'embedding', index: 0, embedding: [1.0, 0.0] }],
                usage: { prompt_tokens: 9, total_tokens: 9, cost: 0.00000018 } }.to_json
      )
      found = chunk('O reembolso sai em até 7 dias úteis.')

      expect(find('reembolso')).to eq([found])
      expect(search_step.output['embedding_error']).to start_with('AutomatoAgents::Knowledge::Embedder::UnexpectedResponseError')
      expect(search_step.cost_usd).to eq(BigDecimal('0.00000018'))
    end

    it 'lets a database failure reach the turn' do
      chunk('O reembolso sai em até 7 dias úteis.')
      allow(AutomatoAgents::Usage::Recorder).to receive(:record!).and_raise(ActiveRecord::StatementInvalid, 'connection lost')

      expect { find('reembolso') }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end
end
