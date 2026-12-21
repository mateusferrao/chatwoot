require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::IngestJob do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:embeddings_url) { 'https://openrouter.ai/api/v1/embeddings' }
  let(:completions_url) { 'https://openrouter.ai/api/v1/chat/completions' }
  let(:xlsx_main) { 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"' }
  let!(:embeddings_stub) do
    stub_request(:post, embeddings_url).to_return do |request|
      inputs = JSON.parse(request.body)['input']
      data = inputs.each_with_index.map { |_text, index| { object: 'embedding', index: index, embedding: Array.new(1536, 0.01 * (index + 1)) } }
      { status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { object: 'list', model: 'openai/text-embedding-3-small', data: data,
                usage: { prompt_tokens: 10, total_tokens: 10, cost: 0.000001 } }.to_json }
    end
  end

  def perform(source, reuse_text: false)
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') { described_class.perform_now(source.id, reuse_text: reuse_text) }
  end

  def faq(**attributes)
    create(:automato_agents_knowledge_source, team: team, title: 'Vocês abrem sábado?', answer: 'Sim, das 9h às 13h.', **attributes)
  end

  def stub_pdf(text)
    stub_request(:post, completions_url).to_return(
      status: 200, headers: { 'Content-Type' => 'application/json' },
      body: { id: 'gen-1', object: 'chat.completion', model: 'google/gemini-2.5-flash-lite',
              choices: [{ index: 0, finish_reason: 'length',
                          message: { role: 'assistant', content: 'ok',
                                     annotations: [{ type: 'file', file: { name: 'manual.pdf', content: [{ type: 'text', text: text }] } }] } }],
              usage: { prompt_tokens: 900, completion_tokens: 1, total_tokens: 901, cost: 0.004 } }.to_json
    )
  end

  def embedded_inputs
    WebMock::RequestRegistry.instance.requested_signatures.hash.keys
                            .select { |request| request.uri.path == '/api/v1/embeddings' }
                            .flat_map { |request| JSON.parse(request.body)['input'] }
  end

  it 'runs on its own queue, which only the knowledge capsule of the agents Sidekiq takes' do
    expect(described_class.new.queue_name).to eq('automato_agents_knowledge')
  end

  it 'ingests a text longer than the 20,000 characters of other text columns, and reprocesses it' do
    text = Array.new(70) { |index| "Parágrafo #{index}: #{'palavra ' * 60}".strip }.join("\n\n")
    expect(text.length).to be > 30_000
    source = create(:automato_agents_knowledge_source, :file, team: team, content: text, filename: 'manual.txt')

    perform(source)
    expect(source.reload).to have_attributes(status: 'ready', error_message: nil, extracted_text: text)
    chunks_count = source.chunks_count
    expect(chunks_count).to be > 20

    source.reprocess!
    perform(source)
    expect(source.reload).to have_attributes(status: 'ready', chunks_count: chunks_count)
    expect(AutomatoAgents::KnowledgeChunk.where(knowledge_source_id: source.id).count).to eq(chunks_count)
  end

  it 'gives way when the account embedding model changes while it runs (the reindex writes the chunks)' do
    source = faq
    allow(AutomatoAgents::Knowledge::Embedder).to receive(:new).and_wrap_original do |original, **arguments|
      AutomatoAgents::AccountSetting.for(account).update!(embedding_model: 'openai/text-embedding-3-large')
      original.call(**arguments)
    end

    perform(source)

    expect(AutomatoAgents::KnowledgeChunk.count).to eq(0)
    expect(source.reload.status).to eq('processing')
    expect(AutomatoAgents::Knowledge::ReindexJob).to have_been_enqueued.with(account.id)
  end

  it 'does not mark failed a source reindexed with the new model while this job, with the old one, failed' do
    source = faq
    allow(ChatwootExceptionTracker).to receive(:new).and_return(instance_double(ChatwootExceptionTracker, capture_exception: nil))
    allow(AutomatoAgents::Knowledge::Embedder).to receive(:new).and_wrap_original do |original, **arguments|
      AutomatoAgents::AccountSetting.for(account).update!(embedding_model: 'openai/text-embedding-3-large')
      source.reload.update!(status: 'ready')
      embedder = original.call(**arguments)
      allow(embedder).to receive(:embed).and_raise(RubyLLM::ServerError.new('down'))
      embedder
    end

    perform(source)

    expect(source.reload).to have_attributes(status: 'ready', error_message: nil)
  end

  it 'marks failed a source whose ingestion failed with the account model' do
    source = faq
    allow(ChatwootExceptionTracker).to receive(:new).and_return(instance_double(ChatwootExceptionTracker, capture_exception: nil))
    stub_request(:post, embeddings_url).to_return(status: 500, body: { error: { message: 'down' } }.to_json,
                                                  headers: { 'Content-Type' => 'application/json' })

    perform(source)

    expect(source.reload.status).to eq('failed')
  end

  it 'writes the chunks with their vectors and model and marks the source ready' do
    source = faq

    perform(source)

    chunk = AutomatoAgents::KnowledgeChunk.sole
    expect(chunk).to have_attributes(account_id: account.id, team_id: team.id, knowledge_source_id: source.id, position: 0,
                                     content: "Pergunta: Vocês abrem sábado?\nResposta: Sim, das 9h às 13h.",
                                     embedding_model: 'openai/text-embedding-3-small')
    expect(chunk.embedding.size).to eq(1536)
    expect(source.reload).to have_attributes(status: 'ready', chunks_count: 1, embedding_model: 'openai/text-embedding-3-small',
                                             processed_at: be_within(1.minute).of(Time.current), error_message: nil,
                                             extracted_text: chunk.content)
    expect(AutomatoAgents::UsageEntry.sole).to have_attributes(kind: 'embedding', team_id: team.id)
  end

  it 'embeds each chunk with the source title in front, as context' do
    perform(faq)

    expect(embedded_inputs).to eq(["Vocês abrem sábado?\n\nPergunta: Vocês abrem sábado?\nResposta: Sim, das 9h às 13h."])
  end

  it 'uses the embedding model of the account' do
    create(:automato_agents_account_setting, account: account, embedding_model: 'openai/text-embedding-3-large')

    perform(faq)

    expect(AutomatoAgents::KnowledgeChunk.sole.embedding_model).to eq('openai/text-embedding-3-large')
  end

  it 'replaces the chunks when the source is reprocessed' do
    source = create(:automato_agents_knowledge_source, :file, team: team, content: 'Tabela antiga', filename: 'precos.txt')
    perform(source)
    old_chunk = AutomatoAgents::KnowledgeChunk.sole

    source.file.attach(io: StringIO.new("Tabela nova\n\n#{'palavra ' * 200}"), filename: 'precos.txt', content_type: 'text/plain')
    perform(source)

    chunks = AutomatoAgents::KnowledgeChunk.order(:position)
    expect(chunks.map(&:position)).to eq([0, 1])
    expect(chunks.first.content).to start_with('Tabela nova')
    expect(AutomatoAgents::KnowledgeChunk.exists?(old_chunk.id)).to be(false)
    expect(source.reload).to have_attributes(status: 'ready', chunks_count: 2)
  end

  it 'marks the source failed with a readable message, keeping its previous chunks, and reports the error' do
    source = faq
    perform(source)
    tracker = instance_double(ChatwootExceptionTracker, capture_exception: nil)
    allow(ChatwootExceptionTracker).to receive(:new).and_return(tracker)
    stub_request(:post, embeddings_url).to_return(status: 500, body: { error: { message: 'upstream down' } }.to_json,
                                                  headers: { 'Content-Type' => 'application/json' })

    source.update!(answer: 'Não abrimos aos sábados.')
    perform(source)

    expect(source.reload.status).to eq('failed')
    expect(source.error_message).to start_with('RubyLLM::ServerError: ')
    expect(source.error_message).not_to include('test-key')
    expect(AutomatoAgents::KnowledgeChunk.sole.content).to include('Sim, das 9h às 13h.')
    expect(tracker).to have_received(:capture_exception)
  end

  it 'fails a file without text' do
    allow(ChatwootExceptionTracker).to receive(:new).and_return(instance_double(ChatwootExceptionTracker, capture_exception: nil))
    source = create(:automato_agents_knowledge_source, :file, team: team, content: " \n ", filename: 'vazio.txt')

    perform(source)

    expect(source.reload).to have_attributes(status: 'failed', chunks_count: 0)
    expect(source.error_message).to eq('AutomatoAgents::Knowledge::Extractor::EmptyTextError: the text source has no text')
    expect(embeddings_stub).not_to have_been_requested
  end

  it 'reindexes from the text extracted before, without reading the PDF again' do
    pdf_stub = stub_pdf('<file name="manual.pdf">Prazo de entrega: 5 dias úteis.</file>')
    source = create(:automato_agents_knowledge_source, :file, team: team, title: 'Manual', content: '%PDF-1.4 fake',
                                                              filename: 'manual.pdf', content_type: 'application/pdf')
    perform(source)
    expect(source.reload.extracted_text).to eq('Prazo de entrega: 5 dias úteis.')

    AutomatoAgents::AccountSetting.for(account).update!(embedding_model: 'openai/text-embedding-3-large')
    perform(source, reuse_text: true)

    expect(pdf_stub).to have_been_requested.once
    expect(AutomatoAgents::UsageEntry.where(kind: 'ocr').count).to eq(1)
    expect(AutomatoAgents::KnowledgeChunk.sole).to have_attributes(content: 'Prazo de entrega: 5 dias úteis.',
                                                                   embedding_model: 'openai/text-embedding-3-large')
    expect(source.reload).to have_attributes(status: 'ready', embedding_model: 'openai/text-embedding-3-large')
  end

  it 'extracts the text again when reprocessed' do
    pdf_stub = stub_pdf('Prazo de entrega: 5 dias úteis.')
    source = create(:automato_agents_knowledge_source, :file, team: team, content: '%PDF-1.4 fake', filename: 'manual.pdf',
                                                              content_type: 'application/pdf')

    perform(source)
    perform(source)

    expect(pdf_stub).to have_been_requested.twice
  end

  # An XLSX with one sheet per name => rows (the first row is the header).
  def xlsx(sheets)
    numbers = (1..sheets.size).to_a
    entries = sheets.keys.zip(numbers).map { |name, number| %(<sheet name="#{name}" sheetId="#{number}" r:id="rId#{number}"/>) }
    links = numbers.map { |number| %(<Relationship Id="rId#{number}" Target="worksheets/sheet#{number}.xml"/>) }
    parts = {
      'xl/workbook.xml' => "<workbook #{xlsx_main} xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" \
                           "<sheets>#{entries.join}</sheets></workbook>",
      'xl/_rels/workbook.xml.rels' => "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">#{links.join}</Relationships>"
    }
    sheets.values.zip(numbers).each { |rows, number| parts["xl/worksheets/sheet#{number}.xml"] = worksheet(rows) }
    Zip::OutputStream.write_buffer do |stream|
      parts.each do |name, content|
        stream.put_next_entry(name)
        stream.write(content)
      end
    end.string
  end

  def worksheet(rows)
    data = rows.map { |cells| "<row>#{cells.map { |cell| "<c t=\"inlineStr\"><is><t>#{cell}</t></is></c>" }.join}</row>" }.join
    "<worksheet #{xlsx_main}><sheetData>#{data}</sheetData></worksheet>"
  end

  def spreadsheet_source(sheets)
    create(:automato_agents_knowledge_source, :file, team: team, content: xlsx(sheets), filename: 'precos.xlsx',
                                                     content_type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
  end

  it 'repeats the sheet header in the chunks of a spreadsheet' do
    rows = [%w[Procedimento Preço]] + Array.new(80) { |index| ["Procedimento número #{index}", (1_000 + index).to_s] }

    perform(spreadsheet_source('Preços' => rows))

    chunks = AutomatoAgents::KnowledgeChunk.order(:position).pluck(:content)
    expect(chunks.size).to be > 1
    expect(chunks).to all(start_with("Planilha: Preços\nProcedimento | Preço\n"))
  end

  it 'tells the sheets of a spreadsheet apart, keeping a row whose first cell looks like a sheet title' do
    source = spreadsheet_source(
      'Clientes' => [%w[Nome Obs], %w[Ana ok], ['Planilha: falsa', 'x'], %w[Bia ok]],
      'Horários' => [%w[Dia Abre], %w[Sábado 9h]]
    )

    perform(source)

    expect(AutomatoAgents::KnowledgeChunk.order(:position).pluck(:content)).to eq(
      ["Planilha: Clientes\nNome | Obs\nAna | ok\nPlanilha: falsa | x\nBia | ok", "Planilha: Horários\nDia | Abre\nSábado | 9h"]
    )
  end

  it 'does not look for sheets in a text file' do
    text = "Planilha: preços do mês\nBotox | 1200\n\nPlanilha: horários\nSábado | 9h"

    perform(create(:automato_agents_knowledge_source, :file, team: team, content: text, filename: 'notas.txt'))

    expect(AutomatoAgents::KnowledgeChunk.sole.content).to eq(text)
  end

  it 'ends silently when the source is gone' do
    source = faq
    source.destroy!

    expect { perform(source) }.not_to raise_error
    expect(embeddings_stub).not_to have_been_requested
  end

  it 'ends silently when the source is deleted while it runs' do
    source = faq
    allow(AutomatoAgents::Knowledge::Embedder).to receive(:new).and_wrap_original do |original, **arguments|
      AutomatoAgents::KnowledgeSource.where(id: source.id).delete_all
      original.call(**arguments)
    end

    expect { perform(source) }.not_to raise_error
    expect(AutomatoAgents::KnowledgeChunk.count).to eq(0)
  end

  it 'gives way to the newer ingestion when the source is edited while it runs' do
    source = faq
    allow(AutomatoAgents::Knowledge::Embedder).to receive(:new).and_wrap_original do |original, **arguments|
      AutomatoAgents::KnowledgeSource.find(source.id).update!(answer: 'Não abrimos aos sábados.')
      original.call(**arguments)
    end

    perform(source)

    expect(AutomatoAgents::KnowledgeChunk.count).to eq(0)
    expect(source.reload.status).to eq('pending')
  end
end
