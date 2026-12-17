require 'rails_helper'

RSpec.describe AutomatoAgents::Media::XlsxText do
  let(:max_chars) { 20_000 }
  let(:main_ns) { 'http://schemas.openxmlformats.org/spreadsheetml/2006/main' }
  let(:rel_ns) { 'http://schemas.openxmlformats.org/officeDocument/2006/relationships' }
  let(:shared_strings) { ['Nome', 'Valor', '<si><r><t>Ana </t></r><r><t>Souza</t></r><rPh><t>アナ</t></rPh></si>'] }
  let(:styles) do
    formats = '<numFmts count="1"><numFmt numFmtId="164" formatCode="dd/mm/yyyy\\ hh:mm"/>' \
              '<numFmt numFmtId="165" formatCode="&quot;R$&quot;\\ #,##0.00"/></numFmts>'
    cell_formats = '<cellXfs count="4"><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="164"><alignment/></xf><xf numFmtId="165"/></cellXfs>'
    %(<styleSheet xmlns="#{main_ns}">#{formats}<cellStyleXfs count="1"><xf numFmtId="14"/></cellStyleXfs>#{cell_formats}</styleSheet>)
  end
  let(:date1904) { false }
  let(:sheet_targets) { {} }
  let(:with_styles) { true }
  let(:sheets) do
    [
      ['Clientes', '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>' \
                   '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="3"><v>1234.5</v></c></row>' \
                   '<row r="3"><c r="A3"/></row><row r="4"><c r="C4" t="b"><v>1</v></c></row>'],
      ['Oculta', '<row r="1"><c r="A1" t="inlineStr"><is><t>segredo</t></is></c></row>', 'hidden'],
      ['Muito oculta', '<row r="1"><c r="A1" t="inlineStr"><is><t>segredo</t></is></c></row>', 'veryHidden'],
      ['Sem linhas', '<row r="1"><c r="A1"/></row>']
    ]
  end

  def sheet_xml(rows)
    %(<worksheet xmlns="#{main_ns}"><sheetData>#{rows}</sheetData></worksheet>)
  end

  def shared_strings_xml
    items = shared_strings.map { |string| string.start_with?('<si>') ? string : "<si><t>#{string}</t></si>" }
    %(<sst xmlns="#{main_ns}">#{items.join}</sst>)
  end

  def workbook_xml
    entries = sheets.each_with_index.map do |(name, _rows, state), index|
      %(<sheet name="#{name}" sheetId="#{index + 1}" r:id="rId#{index + 1}"#{" state=\"#{state}\"" if state}/>)
    end
    %(<workbook xmlns="#{main_ns}" xmlns:r="#{rel_ns}"><workbookPr date1904="#{date1904 ? 1 : 0}"/><sheets>#{entries.join}</sheets></workbook>)
  end

  # sheet_targets: the part of each sheet (by default its own).
  def relationships_xml
    entries = sheets.each_index.map do |index|
      target = index.zero? ? '/xl/worksheets/sheet1.xml' : "worksheets/sheet#{sheet_targets.fetch(index, index) + 1}.xml"
      %(<Relationship Id="rId#{index + 1}" Type="#{rel_ns}/worksheet" Target="#{target}"/>)
    end
    %(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{entries.join}</Relationships>)
  end

  def text
    parts = { 'xl/workbook.xml' => workbook_xml, 'xl/_rels/workbook.xml.rels' => relationships_xml }
    if with_styles
      parts['xl/sharedStrings.xml'] = shared_strings_xml
      parts['xl/styles.xml'] = styles
    end
    sheets.each_with_index { |(_name, rows), index| parts["xl/worksheets/sheet#{index + 1}.xml"] = sheet_xml(rows) }
    bytes = Zip::OutputStream.write_buffer do |zip|
      parts.each do |name, content|
        zip.put_next_entry(name)
        zip.write(content)
      end
    end.string
    described_class.new(AutomatoAgents::Media::OfficePackage.new(bytes), max_chars: max_chars).text
  end

  it 'writes the visible sheets with rows, row by row, with shared, rich and boolean cells in their columns' do
    expect(text).to eq("Planilha: Clientes\nNome | Valor\nAna Souza | 1234.5\n |  | VERDADEIRO")
  end

  context 'with numbers and dates' do
    let(:sheets) do
      [['Datas', '<row><c s="1"><v>45658</v></c><c s="2"><v>45658.75</v></c><c><v>0.30000000000000004</v></c>' \
                 '<c><v>12345678901</v></c><c t="str"><v>=SOMA</v></c><c t="e"><v>#N/A</v></c><c s="1"><v>abc</v></c></row>']]
    end

    it 'shows dates as dd/mm/aaaa, times, rounded numbers and formula results' do
      expect(text).to eq("Planilha: Datas\n01/01/2025 | 01/01/2025 18:00 | 0.3 | 12345678901 | =SOMA | #N/A | abc")
    end

    context 'with the 1904 date system' do
      let(:date1904) { true }

      it 'counts days from 1904' do
        expect(text).to start_with("Planilha: Datas\n02/01/2029 |")
      end
    end
  end

  context 'without shared strings nor styles' do
    let(:with_styles) { false }
    let(:sheets) { [['Simples', '<row><c r="a1" t="inlineStr"><is><t>só texto</t></is></c><c r="?"><v>45658</v></c></row>']] }

    it 'reads inline strings and plain numbers, placing a lowercase or invalid reference by order' do
      expect(text).to eq("Planilha: Simples\nsó texto | 45658")
    end
  end

  context 'with numbers Excel shows in its own way' do
    let(:sheets) { [['Números', '<row><c s="1"><v>1</v></c><c s="1"><v>59</v></c><c s="1"><v>61</v></c><c><v>1e-7</v></c></row>']] }

    it 'keeps the dates before March 1900 on Excel days and small fractions readable' do
      expect(text).to eq("Planilha: Números\n01/01/1900 | 28/02/1900 | 01/03/1900 | 1e-07")
    end
  end

  context 'without any row' do
    let(:sheets) { [['Vazia', ''], ['Também vazia', '<row/>']] }

    it 'is blank' do
      expect(text).to eq('')
    end
  end

  context 'with sheets that point to the same part' do
    let(:sheets) { [['Uma', '<row><c><v>1</v></c></row>'], ['Cópia', ''], ['Outra cópia', '']] }
    let(:sheet_targets) { { 1 => 0, 2 => 0 } }

    it 'reads the part once' do
      expect(text).to eq("Planilha: Uma\n1")
    end
  end

  context 'with many cells pointing to one huge shared string' do
    let(:max_chars) { 1_000 }
    let(:shared_strings) { ['x' * 3_000_000] }
    let(:sheets) { [['Grande', "<row>#{'<c t="s"><v>0</v></c>' * 30}</row>"]] }

    it 'cuts the cells to the characters still missing' do
      expect(text).to eq("Planilha: Grande\n#{'x' * 983}")
    end
  end

  context 'with more columns than read' do
    let(:sheets) { [['Larga', "<row>#{(1..40).map { |n| "<c><v>#{n}</v></c>" }.join}</row>"]] }

    it 'keeps the first MAX_COLUMNS columns' do
      expect(text).to eq("Planilha: Larga\n#{(1..30).to_a.join(' | ')}")
    end
  end

  context 'with a long sheet' do
    let(:max_chars) { 30 }
    let(:sheets) { [['Longa', Array.new(1_000) { '<row><c><v>123456</v></c></row>' }.join], ['Outra', '<row><c><v>1</v></c></row>']] }

    it 'stops at max_chars' do
      expect(text).to eq("Planilha: Longa\n123456\n123456")
    end
  end
end
