require 'rails_helper'

RSpec.describe AutomatoAgents::Media::Converter do
  subject(:converter) { described_class.new(run: run, setting: setting, llm_context: llm_context) }

  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:message) { create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, content: nil) }
  let(:run) do
    AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running',
                                trigger_message_id: message.id, started_at: Time.current)
  end
  let(:setting) { create(:automato_agents_account_setting, account: account) }
  let(:api_key) { 'test-media-key' }
  let(:llm_context) do
    with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: api_key) do
      AutomatoAgents::Llm::OpenRouterProvider.new(account: account).media_context
    end
  end
  let(:completions_url) { 'https://openrouter.ai/api/v1/chat/completions' }
  let(:model_text) { 'Oi, queria saber o preço do plano anual.' }
  let(:reported_cost) { 0.0002 }
  let!(:completion_stub) do
    stub_request(:post, completions_url).to_return(
      status: 200, headers: { 'Content-Type' => 'application/json' },
      body: {
        id: 'gen-1', object: 'chat.completion', model: setting.media_model,
        choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: model_text } }],
        usage: { prompt_tokens: 300, completion_tokens: 20, total_tokens: 320, cost: reported_cost }
      }.to_json
    )
  end

  def attach(file_type, content: 'conteúdo', filename: 'file.bin', content_type: 'application/octet-stream', **attributes)
    message.attachments.create!(
      account: account, file_type: file_type,
      file: { io: StringIO.new(content), filename: filename, content_type: content_type }, **attributes
    )
  end

  def request_body
    JSON.parse(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.last.body)
  end

  # the parts of the user message sent to the model
  def user_parts
    request_body['messages'].last['content']
  end

  def media_step
    run.steps.where(kind: 'media').sole
  end

  describe 'audio' do
    let(:audio) { attach(:audio, content: 'OggS fake opus', filename: 'voice.ogg', content_type: 'audio/ogg', meta: { 'duration' => 19 }) }

    it 'transcribes with the media model into transcribed_text, keeping the other meta keys' do
      expect(converter.convert(audio)).to eq(model_text)

      expect(audio.reload.meta).to eq('duration' => 19, 'transcribed_text' => model_text)
      expect(request_body['model']).to eq('google/gemini-2.5-flash-lite')
      expect(user_parts).to include(
        { 'type' => 'input_audio', 'input_audio' => { 'data' => Base64.strict_encode64('OggS fake opus'), 'format' => 'ogg' } }
      )
    end

    it 'records the transcription in the ledger with the reported cost and a media step' do
      converter.convert(audio)

      entry = AutomatoAgents::UsageEntry.sole
      expect(entry).to have_attributes(kind: 'transcription', cost_source: 'reported', cost_usd: BigDecimal('0.0002'),
                                       model: 'google/gemini-2.5-flash-lite', run_id: run.id, conversation_id: conversation.id)
      expect(media_step).to have_attributes(name: 'audio', cost_usd: BigDecimal('0.0002'), duration_ms: be >= 0)
      expect(media_step.input).to eq('attachment_id' => audio.id, 'message_id' => message.id, 'content_type' => 'audio/ogg')
      expect(media_step.output).to eq('status' => 'converted', 'chars' => model_text.length)
    end

    it 'tells the dashboard the message changed' do
      allow(Rails.configuration.dispatcher).to receive(:dispatch)

      converter.convert(audio)

      expect(Rails.configuration.dispatcher).to have_received(:dispatch).with(Events::Types::MESSAGE_UPDATED, anything,
                                                                              hash_including(message: message))
    end

    it 'reuses the transcription without calling the AI the second time' do
      converter.convert(audio)
      expect(converter.convert(audio.reload)).to eq(model_text)

      expect(completion_stub).to have_been_requested.once
      expect(AutomatoAgents::UsageEntry.count).to eq(1)
      expect(run.steps.where(kind: 'media').map { |step| step.output['status'] }).to eq(%w[converted cached])
    end

    it 'sends the format OpenRouter expects for the content type' do
      converter.convert(attach(:audio, filename: 'voice.m4a', content_type: 'audio/mp4'))

      expect(user_parts.last['input_audio']['format']).to eq('m4a')
    end

    it 'does not open an audio format OpenRouter does not take' do
      expect(converter.convert(attach(:audio, filename: 'voice.webm', content_type: 'audio/webm'))).to be_nil

      expect(completion_stub).not_to have_been_requested
      expect(media_step.output).to eq('status' => 'unsupported')
    end
  end

  describe 'image' do
    let(:image) { attach(:image, content: 'fake jpeg', filename: 'foto.jpg', content_type: 'image/jpeg') }

    it 'describes the image into the meta and records the vision usage and the step' do
      expect(converter.convert(image)).to eq(model_text)

      expect(image.reload.meta).to eq('automato_agents_text' => model_text)
      expect(user_parts).to include({ 'type' => 'image_url',
                                      'image_url' => { 'url' => "data:image/jpeg;base64,#{Base64.strict_encode64('fake jpeg')}" } })
      expect(AutomatoAgents::UsageEntry.sole).to have_attributes(kind: 'vision', cost_source: 'reported', cost_usd: BigDecimal('0.0002'))
      expect(media_step.output).to eq('status' => 'converted', 'chars' => model_text.length)
    end

    it 'reuses the description the second time' do
      converter.convert(image)
      converter.convert(image.reload)

      expect(completion_stub).to have_been_requested.once
    end

    it 'describes a sticker as the reaction it expresses, recording the vision usage' do
      sticker = attach(:image, content: 'fake webp', filename: 'sticker.webp', content_type: 'image/webp')

      expect(converter.convert(sticker)).to eq(model_text)

      expect(sticker.reload.meta).to eq('automato_agents_text' => model_text)
      expect(user_parts).to include({ 'type' => 'text', 'text' => described_class::PROMPTS.fetch(:sticker) })
      expect(user_parts).to include({ 'type' => 'image_url',
                                      'image_url' => { 'url' => "data:image/webp;base64,#{Base64.strict_encode64('fake webp')}" } })
      expect(AutomatoAgents::UsageEntry.sole.kind).to eq('vision')
    end

    it 'does not open an image format it does not read' do
      expect(converter.convert(attach(:image, filename: 'foto.heic', content_type: 'image/heic'))).to be_nil

      expect(completion_stub).not_to have_been_requested
      expect(media_step.output).to eq('status' => 'unsupported')
    end
  end

  describe 'PDF' do
    let(:pdf) { attach(:file, content: '%PDF-1.4 fake', filename: 'boleto.pdf', content_type: 'application/pdf') }

    it 'reads the PDF with the file-parser plugin and the account engine, recording the OCR usage' do
      setting.update!(pdf_engine: 'mistral-ocr')

      expect(converter.convert(pdf)).to eq(model_text)

      expect(request_body['plugins']).to eq([{ 'id' => 'file-parser', 'pdf' => { 'engine' => 'mistral-ocr' } }])
      expect(user_parts).to include(
        { 'type' => 'file',
          'file' => { 'filename' => 'boleto.pdf', 'file_data' => "data:application/pdf;base64,#{Base64.strict_encode64('%PDF-1.4 fake')}" } }
      )
      expect(pdf.reload.meta).to eq('automato_agents_text' => model_text)
      expect(AutomatoAgents::UsageEntry.sole).to have_attributes(kind: 'ocr', cost_source: 'reported', cost_usd: BigDecimal('0.0002'))
      expect(media_step.output).to eq('status' => 'converted', 'chars' => model_text.length)
    end

    it 'uses the native engine by default' do
      converter.convert(pdf)

      expect(request_body['plugins']).to eq([{ 'id' => 'file-parser', 'pdf' => { 'engine' => 'native' } }])
    end

    it 'caps the paid output of the model' do
      converter.convert(pdf)

      expect(request_body['max_tokens']).to eq(described_class::MAX_OUTPUT_TOKENS)
    end

    it 'reuses the text the second time' do
      converter.convert(pdf)
      converter.convert(pdf.reload)

      expect(completion_stub).to have_been_requested.once
    end
  end

  describe 'text files' do
    it 'reads a TXT directly, without AI, into the meta' do
      file = attach(:file, content: "Pedido 123\nEntregar na portaria", filename: 'pedido.txt', content_type: 'text/plain')

      expect(converter.convert(file)).to eq("Pedido 123\nEntregar na portaria")

      expect(file.reload.meta).to eq('automato_agents_text' => "Pedido 123\nEntregar na portaria")
      expect(completion_stub).not_to have_been_requested
      expect(AutomatoAgents::UsageEntry.count).to eq(0)
      expect(media_step).to have_attributes(name: 'file', cost_usd: nil)
      expect(media_step.output).to eq('status' => 'converted', 'chars' => 31)
    end

    it 'reads a CSV by its extension and only up to the character limit' do
      stub_const("#{described_class}::MAX_TEXT_CHARS", 10)
      file = attach(:file, content: 'nome,valor;ana,10', filename: 'lista.csv', content_type: 'application/octet-stream')

      expect(converter.convert(file)).to eq('nome,valor')
    end

    it 'reads a Windows-1252 file with its accents and drops NUL bytes' do
      content = "Pre\xE7o;Observa\xE7\xE3o\nLimpeza;R$ 180\u0000".b
      file = attach(:file, content: content, filename: 'tabela.csv', content_type: 'text/csv')

      expect(converter.convert(file)).to eq("Preço;Observação\nLimpeza;R$ 180")
      expect(file.reload.meta).to eq('automato_agents_text' => "Preço;Observação\nLimpeza;R$ 180")
    end

    it 'reads a file without the OpenRouter key, as it needs no AI' do
      file = attach(:file, content: 'texto', filename: 'nota.txt', content_type: 'text/plain')

      with_modified_env(AUTOMATO_AGENTS_OPENROUTER_API_KEY: nil) do
        expect(described_class.new(run: run, setting: setting).convert(file)).to eq('texto')
      end
    end

    it 'reuses the text the second time' do
      file = attach(:file, content: 'texto', filename: 'nota.txt', content_type: 'text/plain')
      converter.convert(file)

      expect(converter.convert(file.reload)).to eq('texto')
      expect(run.steps.where(kind: 'media').map { |step| step.output['status'] }).to eq(%w[converted cached])
    end
  end

  describe 'office files' do
    docx_type = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
    xlsx_type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'

    def zip(parts)
      Zip::OutputStream.write_buffer do |stream|
        parts.each do |name, content|
          stream.put_next_entry(name)
          stream.write(content)
        end
      end.string
    end

    def docx(*paragraphs)
      body = paragraphs.map { |text| "<w:p><w:r><w:t>#{text}</w:t></w:r></w:p>" }.join
      zip('word/document.xml' => %(<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{body}</w:body></w:document>))
    end

    def xlsx
      main = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
      zip(
        'xl/workbook.xml' => "<workbook #{main} xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" \
                             '<sheets><sheet name="Preços" sheetId="1" r:id="rId1"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels' => '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' \
                                        '<Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
        'xl/worksheets/sheet1.xml' => "<worksheet #{main}><sheetData><row><c t=\"inlineStr\"><is><t>Limpeza</t></is></c>" \
                                      '<c><v>180</v></c></row></sheetData></worksheet>'
      )
    end

    it 'reads a DOCX without AI into the meta' do
      file = attach(:file, content: docx('Orçamento', 'Limpeza de pele'), filename: 'orcamento.docx', content_type: docx_type)

      expect(converter.convert(file)).to eq("Orçamento\nLimpeza de pele")

      expect(file.reload.meta).to eq('automato_agents_text' => "Orçamento\nLimpeza de pele")
      expect(completion_stub).not_to have_been_requested
      expect(AutomatoAgents::UsageEntry.count).to eq(0)
      expect(media_step).to have_attributes(name: 'file', cost_usd: nil)
      expect(media_step.output).to eq('status' => 'converted', 'chars' => 25)
    end

    it 'reads an XLSX sent as a generic file by its extension' do
      file = attach(:file, content: xlsx, filename: 'precos.xlsx', content_type: 'application/zip')

      expect(converter.convert(file)).to eq("Planilha: Preços\nLimpeza | 180")
      expect(completion_stub).not_to have_been_requested
    end

    it 'reads an XLSX by its content type, whatever its name' do
      file = attach(:file, content: xlsx, filename: 'planilha', content_type: xlsx_type)

      expect(converter.convert(file)).to eq("Planilha: Preços\nLimpeza | 180")
    end

    it 'does not open a legacy Word file renamed to .docx' do
      expect(converter.convert(attach(:file, filename: 'contrato.docx', content_type: 'application/msword'))).to be_nil

      expect(media_step.output).to eq('status' => 'unsupported')
    end

    it 'fails a DOCX without text and a damaged file, leaving them without text' do
      allow(ChatwootExceptionTracker).to receive(:new).and_return(instance_double(ChatwootExceptionTracker, capture_exception: nil))
      empty = attach(:file, content: docx, filename: 'vazio.docx', content_type: docx_type)
      damaged = attach(:file, content: 'não é um zip', filename: 'quebrado.xlsx', content_type: xlsx_type)

      expect(converter.convert(empty)).to be_nil
      expect(converter.convert(damaged)).to be_nil

      expect([empty.reload.meta, damaged.reload.meta]).to eq([{}, {}])
      expect(run.steps.where(kind: 'media').map { |step| step.output['status'] }).to eq(%w[failed failed])
    end
  end

  describe 'location' do
    it 'writes the place and the coordinates without AI' do
      location = message.attachments.create!(account: account, file_type: :location, coordinates_lat: -23.55, coordinates_long: -46.63,
                                             fallback_title: 'Loja Centro, Rua A, 10')

      expect(converter.convert(location)).to eq('Loja Centro, Rua A, 10 - coordenadas -23.55, -46.63')

      expect(location.reload.meta).to eq('automato_agents_text' => 'Loja Centro, Rua A, 10 - coordenadas -23.55, -46.63')
      expect(completion_stub).not_to have_been_requested
      expect(converter.convert(location)).to eq('Loja Centro, Rua A, 10 - coordenadas -23.55, -46.63')
      expect(run.steps.where(kind: 'media').map { |step| step.output['status'] }).to eq(%w[converted cached])
    end
  end

  describe 'limits and failures' do
    it 'does not open a file over the account limit' do
      setting.update!(media_max_file_mb: 1)
      audio = attach(:audio, content: 'a' * (1.megabyte + 1), filename: 'longo.ogg', content_type: 'audio/ogg')

      expect(converter.convert(audio)).to be_nil

      expect(completion_stub).not_to have_been_requested
      expect(audio.reload.meta).to eq({})
      expect(media_step.output).to eq('status' => 'too_large', 'reason' => 'over 1 MB')
    end

    it 'does not open a video nor a legacy office file' do
      expect(converter.convert(attach(:video, filename: 'video.mp4', content_type: 'video/mp4'))).to be_nil
      expect(converter.convert(attach(:file, filename: 'contrato.doc', content_type: 'application/msword'))).to be_nil
      expect(converter.convert(attach(:file, filename: 'tabela.xls', content_type: 'application/vnd.ms-excel'))).to be_nil

      expect(completion_stub).not_to have_been_requested
      expect(run.steps.where(kind: 'media').map { |step| step.output['status'] }).to eq(%w[unsupported unsupported unsupported])
    end

    it 'reports a failure of the AI and leaves the attachment without text' do
      stub_request(:post, completions_url).to_return(status: 500, body: { error: { message: 'down' } }.to_json,
                                                     headers: { 'Content-Type' => 'application/json' })
      tracker = instance_double(ChatwootExceptionTracker, capture_exception: nil)
      allow(ChatwootExceptionTracker).to receive(:new).and_return(tracker)
      image = attach(:image, filename: 'foto.png', content_type: 'image/png')

      expect(converter.convert(image)).to be_nil

      expect(tracker).to have_received(:capture_exception)
      expect(image.reload.meta).to eq({})
      expect(media_step.output).to eq('status' => 'failed', 'reason' => 'RubyLLM::ServerError')
    end

    it 'records the usage and fails when the model returns no text' do
      allow(ChatwootExceptionTracker).to receive(:new).and_return(instance_double(ChatwootExceptionTracker, capture_exception: nil))
      stub_request(:post, completions_url).to_return(
        status: 200, headers: { 'Content-Type' => 'application/json' },
        body: { id: 'gen-2', object: 'chat.completion', model: setting.media_model,
                choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: '' } }],
                usage: { prompt_tokens: 3, completion_tokens: 0, total_tokens: 3, cost: 0.00001 } }.to_json
      )

      expect(converter.convert(attach(:image, filename: 'foto.png', content_type: 'image/png'))).to be_nil

      expect(AutomatoAgents::UsageEntry.sole.kind).to eq('vision')
      expect(media_step.output).to eq('status' => 'failed', 'reason' => 'AutomatoAgents::Media::Converter::BlankTextError')
      expect(media_step.cost_usd).to eq(BigDecimal('0.00001'))
    end
  end
end
