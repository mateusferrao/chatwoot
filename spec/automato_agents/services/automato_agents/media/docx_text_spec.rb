require 'rails_helper'

RSpec.describe AutomatoAgents::Media::DocxText do
  let(:max_chars) { 20_000 }

  def docx(body)
    xml = %(<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>#{body}</w:body></w:document>)
    bytes = Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry('word/document.xml')
      zip.write(xml)
    end.string
    AutomatoAgents::Media::OfficePackage.new(bytes)
  end

  def text_of(body)
    described_class.new(docx(body), max_chars: max_chars).text
  end

  it 'reads the paragraphs in order, with tabs, line breaks and decoded entities' do
    body = '<w:p><w:r><w:t xml:space="preserve">Preço &amp; prazo: </w:t></w:r><w:r><w:tab/><w:t>R$ 90</w:t></w:r></w:p>' \
           '<w:p><w:r><w:t>Linha 1</w:t><w:br/><w:t>Linha 2</w:t></w:r></w:p>'

    expect(text_of(body)).to eq("Preço & prazo: \tR$ 90\nLinha 1\nLinha 2")
  end

  it 'writes each table row on one line with the cells separated' do
    row = lambda do |*cells|
      "<w:tr>#{cells.map { |cell| "<w:tc><w:p><w:r><w:t>#{cell}</w:t></w:r></w:p></w:tc>" }.join}</w:tr>"
    end
    body = "<w:p><w:r><w:t>Tabela de preços</w:t></w:r></w:p><w:tbl>#{row.call('Plano', 'Valor')}#{row.call('Anual', 'R$ 900')}</w:tbl>"

    expect(text_of(body)).to eq("Tabela de preços\nPlano | Valor\nAnual | R$ 900")
  end

  it 'leaves out deleted text, field codes and empty paragraphs' do
    body = '<w:p><w:del><w:r><w:delText>antigo</w:delText></w:r></w:del><w:r><w:t>novo</w:t></w:r></w:p><w:p/><w:p/><w:p/>' \
           '<w:p><w:r><w:instrText>PAGE</w:instrText></w:r><w:r><w:t>fim</w:t></w:r></w:p>'

    expect(text_of(body)).to eq("novo\n\nfim")
  end

  it 'reads a text box once and a moved paragraph once' do
    mc = 'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"'
    box = '<w:p><w:r><w:t>CAIXA</w:t></w:r></w:p>'
    body = "<w:p><w:r><w:t>Antes</w:t></w:r><mc:AlternateContent #{mc}><mc:Choice Requires=\"wps\"><w:drawing>#{box}</w:drawing></mc:Choice>" \
           "<mc:Fallback><w:pict>#{box}</w:pict></mc:Fallback></mc:AlternateContent></w:p>" \
           '<w:moveFrom><w:p><w:r><w:t>movido</w:t></w:r></w:p></w:moveFrom><w:p><w:r><w:t>depois</w:t></w:r></w:p>' \
           '<w:moveTo><w:p><w:r><w:t>movido</w:t></w:r></w:p></w:moveTo>'

    expect(text_of(body)).to eq("AntesCAIXA\n\ndepois\nmovido")
  end

  it 'does not load external entities' do
    xml = %(<?xml version="1.0"?><!DOCTYPE d [<!ENTITY x SYSTEM "file:///etc/passwd">]>) +
          %(<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>a&x;b</w:t></w:r></w:p></w:body></w:document>)
    bytes = Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry('word/document.xml')
      zip.write(xml)
    end.string

    expect(described_class.new(AutomatoAgents::Media::OfficePackage.new(bytes), max_chars: max_chars).text).to eq('ab')
  end

  context 'with a long document' do
    let(:max_chars) { 12 }

    it 'stops at max_chars' do
      body = Array.new(1_000) { '<w:p><w:r><w:t>parágrafo</w:t></w:r></w:p>' }.join

      expect(text_of(body)).to eq("parágrafo\npa")
    end
  end

  it 'is blank without a document part' do
    bytes = Zip::OutputStream.write_buffer { |zip| zip.put_next_entry('outro.xml') }.string

    expect(described_class.new(AutomatoAgents::Media::OfficePackage.new(bytes), max_chars: max_chars).text).to eq('')
  end
end
