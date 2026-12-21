require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::ReindexJob do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }

  it 'runs on the knowledge queue, like the ingestions it enqueues' do
    expect(described_class.new.queue_name).to eq('automato_agents_knowledge')
  end

  it 'reindexes a source with a long extracted text without loading it' do
    source = create(:automato_agents_knowledge_source, team: team)
    source.update!(status: 'ready', extracted_text: 'a' * 30_000)
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] }

    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { described_class.perform_now(account.id) }

    expect(source.reload.status).to eq('pending')
    expect(queries.grep(/automato_agents_knowledge_sources/).grep(/extracted_text|automato_agents_knowledge_sources"\.\*/)).to eq([])
  end

  it 'puts every source of the account back to pending and enqueues it, in batches, reusing the extracted text' do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    sources = create_list(:automato_agents_knowledge_source, 3, team: team)
    sources.each { |source| source.update!(status: 'ready') }
    other = create(:automato_agents_knowledge_source, team: create(:automato_agents_team))
    other.update!(status: 'ready')
    clear_enqueued_jobs

    described_class.perform_now(account.id)

    expect(sources.map { |source| source.reload.status }).to eq(%w[pending pending pending])
    expect(other.reload.status).to eq('ready')
    ingest_jobs = enqueued_jobs.select { |job| job['job_class'] == 'AutomatoAgents::Knowledge::IngestJob' }
    expect(ingest_jobs.map { |job| job['arguments'].first }).to match_array(sources.map(&:id))
    expect(ingest_jobs.map { |job| job['arguments'].last['reuse_text'] }).to all(be(true))
  end

  it 'reembeds the base with the new model once the account changes it, without reading its files again' do
    setting = create(:automato_agents_account_setting, account: account)
    source = create(:automato_agents_knowledge_source, team: team)
    source.update!(status: 'ready', extracted_text: "Pergunta: Abrem sábado?\nResposta: Sim.", embedding_model: setting.embedding_model)
    extractor = class_spy(AutomatoAgents::Knowledge::Extractor)
    stub_const('AutomatoAgents::Knowledge::Extractor', extractor)
    stub_request(:post, 'https://openrouter.ai/api/v1/embeddings').to_return(
      status: 200, headers: { 'Content-Type' => 'application/json' },
      body: { object: 'list', model: 'openai/text-embedding-3-large', data: [{ object: 'embedding', index: 0, embedding: Array.new(1536, 0.1) }],
              usage: { prompt_tokens: 5, total_tokens: 5, cost: 0.0000002 } }.to_json
    )

    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') do
      perform_enqueued_jobs { setting.update!(embedding_model: 'openai/text-embedding-3-large') }
    end

    expect(extractor).not_to have_received(:new)
    expect(source.reload).to have_attributes(status: 'ready', embedding_model: 'openai/text-embedding-3-large', chunks_count: 1)
    expect(AutomatoAgents::KnowledgeChunk.sole.embedding_model).to eq('openai/text-embedding-3-large')
  end
end
