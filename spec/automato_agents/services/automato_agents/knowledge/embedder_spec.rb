require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::Embedder do
  subject(:embedder) { described_class.new(team: team, model: 'openai/text-embedding-3-small') }

  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:embeddings_url) { 'https://openrouter.ai/api/v1/embeddings' }

  # Answers each call with one vector per input text, its first value the text position in the call.
  def stub_embeddings(dimensions: 1536)
    stub_request(:post, embeddings_url).to_return do |request|
      inputs = JSON.parse(request.body)['input']
      data = inputs.each_index.map do |index|
        { object: 'embedding', index: index, embedding: [index.to_f] + Array.new(dimensions - 1, 0.5) }
      end
      { status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { object: 'list', model: 'openai/text-embedding-3-small', data: data,
                usage: { prompt_tokens: inputs.size * 10, total_tokens: inputs.size * 10, cost: 0.000001 } }.to_json }
    end
  end

  def embed(texts)
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') { embedder.embed(texts) }
  end

  it 'embeds in batches of 64 texts, asking for 1536 dimensions, and returns the vectors in order' do
    stub = stub_embeddings
    texts = Array.new(130) { |index| "Trecho #{index}" }

    vectors = embed(texts)

    expect(stub).to have_been_requested.times(3)
    bodies = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.map { |request| JSON.parse(request.body) }
    expect(bodies.map { |body| body['input'].size }).to contain_exactly(64, 64, 2)
    expect(bodies).to all(include('model' => 'openai/text-embedding-3-small', 'dimensions' => 1536))
    expect(vectors.size).to eq(130)
    expect(vectors).to all(have_attributes(size: 1536))
    expect(vectors.map(&:first).first(3)).to eq([0.0, 1.0, 2.0])
    expect(vectors[64].first).to eq(0.0)
  end

  it 'records each call in the ledger as embedding, with the team and the reported cost' do
    stub_embeddings

    embed(Array.new(65) { |index| "Trecho #{index}" })

    entries = AutomatoAgents::UsageEntry.order(:id)
    expect(entries.size).to eq(2)
    expect(entries).to all(have_attributes(kind: 'embedding', team_id: team.id, account_id: account.id, model: 'openai/text-embedding-3-small',
                                           cost_source: 'reported', cost_usd: BigDecimal('0.000001')))
    expect(entries.map(&:input_tokens)).to eq([640, 10])
  end

  it 'records the calls with the run and its conversation when it embeds for a turn' do
    stub_embeddings
    conversation = create(:conversation, account: account)
    run = AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', trigger_message_id: 1,
                                      started_at: Time.current)
    embedder = described_class.new(team: team, model: 'openai/text-embedding-3-small', run: run)

    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') { embedder.embed(['Quanto custa?']) }

    expect(embedder.usage_entries).to eq([AutomatoAgents::UsageEntry.sole])
    expect(AutomatoAgents::UsageEntry.sole).to have_attributes(kind: 'embedding', team_id: team.id, run_id: run.id, conversation_id: conversation.id)
  end

  it 'fails when the model returns vectors of another size' do
    stub_embeddings(dimensions: 768)

    expect { embed(['Trecho']) }.to raise_error(described_class::UnexpectedResponseError, /1536 dimensions/)
  end
end
