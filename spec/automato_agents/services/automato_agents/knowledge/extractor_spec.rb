require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::Extractor do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:completions_url) { 'https://openrouter.ai/api/v1/chat/completions' }

  def file_source(content, filename:, content_type:)
    create(:automato_agents_knowledge_source, :file, team: team, title: 'Manual', content: content, filename: filename,
                                                     content_type: content_type)
  end

  def extract(source)
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: 'test-key') { described_class.new(source).text }
  end

  def zip(parts)
    Zip::OutputStream.write_buffer do |stream|
      parts.each do |name, content|
        stream.put_next_entry(name)
        stream.write(content)
      end
    end.string
  end

  it 'writes a FAQ as a question and its answer' do
    source = create(:automato_agents_knowledge_source, team: team, title: ' Vocês abrem sábado? ', answer: 'Sim, das 9h às 13h. ')

    expect(extract(source)).to eq("Pergunta: Vocês abrem sábado?\nResposta: Sim, das 9h às 13h.")
  end

  describe 'text files' do
    it 'reads a Windows-1252 CSV with its accents, dropping NUL bytes' do
      source = file_source("Servi\xE7o;Pre\xE7o\nLimpeza;R$ 180\u0000".b, filename: 'precos.csv', content_type: 'text/csv')

      expect(extract(source)).to eq("Serviço;Preço\nLimpeza;R$ 180")
    end

    it 'cuts a text over MAX_SOURCE_CHARS and logs the cut' do
      stub_const("#{described_class}::MAX_SOURCE_CHARS", 10)
      allow(Rails.logger).to receive(:warn)
      source = file_source('ação ' * 10, filename: 'longo.txt', content_type: 'text/plain')

      expect(extract(source)).to eq('ação ação ')
      expect(Rails.logger).to have_received(:warn).with(/knowledge source=#{source.id} text cut at 10 characters/)
    end

    it 'keeps lines that look like PDF page markers or images: only the PDF OCR text is cleaned' do
      source = file_source("Turmas\n1/7\n![foto](foto.png)", filename: 'turmas.txt', content_type: 'text/plain')

      expect(extract(source)).to eq("Turmas\n1/7\n![foto](foto.png)")
    end

    it 'fails an empty file' do
      source = file_source("  \n ", filename: 'vazio.txt', content_type: 'text/plain')

      expect { extract(source) }.to raise_error(described_class::EmptyTextError)
    end
  end

  describe 'office files' do
    it 'reads a DOCX' do
      body = %w[Orçamento Botox].map { |text| "<w:p><w:r><w:t>#{text}</w:t></w:r></w:p>" }.join
      docx = zip('word/document.xml' => %(<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{body}</w:body></w:document>))
      source = file_source(docx, filename: 'orcamento.docx', content_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document')

      expect(extract(source)).to eq("Orçamento\nBotox")
    end

    it 'reads an XLSX sheet by sheet' do
      main = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
      rows = [%w[Procedimento Preço], %w[Botox 1200]].map do |cells|
        "<row>#{cells.map { |cell| "<c t=\"inlineStr\"><is><t>#{cell}</t></is></c>" }.join}</row>"
      end
      xlsx = zip(
        'xl/workbook.xml' => "<workbook #{main} xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" \
                             '<sheets><sheet name="Preços" sheetId="1" r:id="rId1"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels' => '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' \
                                        '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
        'xl/worksheets/sheet1.xml' => "<worksheet #{main}><sheetData>#{rows.join}</sheetData></worksheet>"
      )
      source = file_source(xlsx, filename: 'precos.xlsx', content_type: 'application/octet-stream')

      expect(extract(source)).to eq("Planilha: Preços\nProcedimento | Preço\nBotox | 1200")
    end
  end

  describe 'PDF' do
    let(:source) { file_source('%PDF-1.4 fake', filename: 'manual.pdf', content_type: 'application/pdf') }
    let(:annotations) do
      [{ type: 'file', file: { hash: 'abc', name: 'manual.pdf',
                               content: [{ type: 'text', text: "<file name=\"manual.pdf\">\nPágina 1: preços\n\nPágina 2: prazos\n</file>" }] } }]
    end

    before { stub_completion(annotations) }

    def stub_completion(annotations)
      stub_request(:post, completions_url).to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { id: 'gen-1', object: 'chat.completion', model: 'google/gemini-2.5-flash-lite',
                choices: [{ index: 0, finish_reason: 'length', message: { role: 'assistant', content: 'ok', annotations: annotations }.compact }],
                usage: { prompt_tokens: 900, completion_tokens: 1, total_tokens: 901, cost: 0.004 } }.to_json
      )
    end

    def request_body
      JSON.parse(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.last.body)
    end

    it 'reads the text of the file annotation with the account knowledge PDF engine, unwrapped' do
      expect(extract(source)).to eq("Página 1: preços\n\nPágina 2: prazos")

      expect(request_body['plugins']).to eq([{ 'id' => 'file-parser', 'pdf' => { 'engine' => 'mistral-ocr' } }])
      expect(request_body['model']).to eq('google/gemini-2.5-flash-lite')
      expect(request_body['max_tokens']).to eq(described_class::PDF_MAX_OUTPUT_TOKENS)
      expect(request_body['messages'].last['content']).to include(
        { 'type' => 'file', 'file' => { 'filename' => 'manual.pdf',
                                        'file_data' => "data:application/pdf;base64,#{Base64.strict_encode64('%PDF-1.4 fake')}" } }
      )
    end

    it 'records the OCR in the ledger with the team' do
      extract(source)

      expect(AutomatoAgents::UsageEntry.sole).to have_attributes(kind: 'ocr', cost_source: 'reported', cost_usd: BigDecimal('0.004'),
                                                                 team_id: team.id, account_id: account.id, run_id: nil)
    end

    it 'uses the engine set on the account' do
      create(:automato_agents_account_setting, account: account, knowledge_pdf_engine: 'cloudflare-ai')

      extract(source)

      expect(request_body['plugins']).to eq([{ 'id' => 'file-parser', 'pdf' => { 'engine' => 'cloudflare-ai' } }])
    end

    it 'drops the page markers and image references the OCR leaves in the text, keeping the tables' do
      ocr_text = Rails.root.join('spec/fixtures/files/automato_agents/knowledge_pdf_ocr.md').read
      wrapped = "<file name=\"manual.pdf\">\n#{ocr_text}</file>"
      stub_completion([{ type: 'file', file: { name: 'manual.pdf', content: [{ type: 'text', text: wrapped }] } }])

      text = extract(source)

      expect(text.lines(chomp: true)).not_to include('1/7', '6 / 7', '7/7')
      expect(text).not_to include('![img-', 'img-0.jpeg', "\n\n\n")
      expect(text).to start_with('# Filtro inicial com IA no atendimento')
      expect(text).to include("| --- | --- | --- | --- |\n| 1. Acesso |", 'prazo de 7 dias', "cancelamento e reembolso |\n\n## Categorias")
      expect(text).to end_with('por causa do prazo de 7 dias.')
    end

    def ocr_returns(text)
      stub_completion([{ type: 'file', file: { name: 'manual.pdf', content: [{ type: 'text', text: text }] } }])
    end

    it 'keeps lines that are not part of a page sequence: a lone date or dose, a fraction in a sentence' do
      ocr_returns("Atendimento 24/7 pelo WhatsApp.\n22/09\n09/12\nDose:\n1/2\n3/7 das turmas lotaram\n\n1/7")

      expect(extract(source)).to eq("Atendimento 24/7 pelo WhatsApp.\n22/09\n09/12\nDose:\n1/2\n3/7 das turmas lotaram\n\n1/7")
    end

    it 'drops a page sequence, also with Windows line breaks, keeping a lone line with another total' do
      ocr_returns("Preços\r\n\r\n1/7\r\nPrazos\r\n2 / 7\r\nAula 1/2\r\n1/2\r\n\r\n4/7\r\nFim")

      expect(extract(source)).to eq("Preços\n\nPrazos\nAula 1/2\n1/2\n\nFim")
    end

    it 'fails a PDF without annotation, after recording the paid call' do
      stub_completion(nil)

      expect { extract(source) }.to raise_error(described_class::EmptyTextError, 'the PDF reader (mistral-ocr) returned no text')
      expect(AutomatoAgents::UsageEntry.sole.kind).to eq('ocr')
    end
  end
end
