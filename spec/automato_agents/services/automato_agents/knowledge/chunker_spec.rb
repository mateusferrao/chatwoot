require 'rails_helper'

RSpec.describe AutomatoAgents::Knowledge::Chunker do
  def chunks(text, spreadsheet: false)
    described_class.new(text, spreadsheet: spreadsheet).chunks
  end

  # A paragraph of length characters made of words.
  def paragraph(label, length)
    words = Array.new((length / 10.0).ceil) { |index| "#{label}#{index.to_s.rjust(9 - label.length, '0')}" }
    words.join(' ').first(length).strip
  end

  it 'returns no chunks for a blank text' do
    expect(chunks('')).to eq([])
    expect(chunks(" \n\n ")).to eq([])
    expect(chunks(nil)).to eq([])
  end

  it 'keeps a short text in one chunk' do
    expect(chunks("Horário: 9h às 18h.\n\nAtendemos aos sábados.")).to eq(["Horário: 9h às 18h.\n\nAtendemos aos sábados."])
  end

  it 'cuts between paragraphs, each chunk starting with the end of the previous one' do
    first = paragraph('a', 700)
    second = paragraph('b', 700)
    third = paragraph('c', 700)

    result = chunks([first, second, third].join("\n\n"))

    expect(result).to match([first, end_with("\n\n#{second}"), end_with("\n\n#{third}")])
    expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
    overlap = result[1].delete_suffix("\n\n#{second}")
    expect(first).to end_with(overlap)
    expect(overlap.length).to be_between(150, described_class::OVERLAP_CHARS)
    expect(overlap).to match(/\Aa\d+/) # starts at a word
  end

  it 'cuts a paragraph too long for a chunk between lines, then between words, never in a word' do
    lines = Array.new(5) { |index| paragraph("l#{index}", 350) }
    long_line = paragraph('w', 3_000)

    result = chunks("#{lines.join("\n")}\n\n#{long_line}")

    expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
    words = result.flat_map(&:split)
    expect(words - (lines + [long_line]).flat_map(&:split)).to eq([])
    expect(result.first).to start_with(lines[0])
    expect(result.first.split("\n").last).to eq(lines[2]) # the first three lines fit
  end

  it 'cuts in the middle only a word longer than a chunk' do
    result = chunks('x' * 2_500)

    expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
    expect(result.first).to eq('x' * described_class::MAX_PIECE_CHARS)
  end

  it 'repeats the sheet name and header at the start of every chunk of a sheet, without overlap' do
    rows = Array.new(60) { |index| "Procedimento #{index} | #{1_000 + index} | Duração de #{index} minutos" }
    # as Media::XlsxText writes it: a blank line before each sheet but the first
    text = "Planilha: Preços\nProcedimento | Preço | Observação\n#{rows.join("\n")}\n\nPlanilha: Horários\nDia | Abre\nSábado | 9h"

    result = chunks(text, spreadsheet: true)

    price_chunks = result.select { |chunk| chunk.start_with?("Planilha: Preços\nProcedimento | Preço | Observação\n") }
    expect(price_chunks.size).to be > 1
    expect(result - price_chunks).to eq(["Planilha: Horários\nDia | Abre\nSábado | 9h"])
    expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
    body_rows = price_chunks.flat_map { |chunk| chunk.split("\n").drop(2) }
    expect(body_rows).to eq(rows)
  end

  it 'takes as a sheet only a title after a blank line, not a cell that starts like one' do
    text = "Planilha: Clientes\nNome | Obs\nAna | ok\nPlanilha: falsa | x\nBia | ok\n\nPlanilha: Horários\nDia | Abre\nSábado | 9h"

    expect(chunks(text, spreadsheet: true)).to eq(
      ["Planilha: Clientes\nNome | Obs\nAna | ok\nPlanilha: falsa | x\nBia | ok", "Planilha: Horários\nDia | Abre\nSábado | 9h"]
    )
  end

  it 'does not look for sheets in a text that is not a spreadsheet' do
    text = "Planilha: preços do mês\nBotox | 1200\n\nPlanilha: horários\nSábado | 9h"

    expect(chunks(text)).to eq([text])
  end

  it 'chunks a spreadsheet text without a sheet title as plain text' do
    expect(chunks('Botox | 1200', spreadsheet: true)).to eq(['Botox | 1200'])
  end

  describe 'markdown tables (the PDF OCR text)' do
    let(:ocr_text) { Rails.root.join('spec/fixtures/files/automato_agents/knowledge_pdf_ocr.md').read }
    let(:header) { "| Opção para o cliente | Casos que aparecem | O que a IA pergunta a mais | Etiqueta que já existe |\n| --- | --- | --- | --- |" }
    let(:rows) { ocr_text.lines(chomp: true).grep(/\A\| \d\. /) }

    it 'starts a chunk that continues a table with its header and separator lines, so each piece reads alone' do
      result = chunks(ocr_text)

      table_chunks = result.select { |chunk| rows.any? { |row| chunk.include?(row) } }
      expect(table_chunks.size).to be > 1
      expect(table_chunks).to all(include("#{header}\n"))
      expect(table_chunks.drop(1)).to all(start_with("#{header}\n"))
      expect(table_chunks.flat_map { |chunk| chunk.lines(chomp: true) & rows }.uniq).to eq(rows)
      expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
    end

    it 'keeps a long table within the chunk size, its header in every chunk' do
      table_header = "| #{Array.new(6) { |index| "Coluna #{index}" }.join(' | ')} |\n|#{' --- |' * 6}"
      table_rows = Array.new(40) { |index| "| Serviço #{index} | #{'detalhe ' * 8}| R$ #{100 + index} | 30 min | sim | não |" }

      result = chunks("Tabela de serviços:\n\n#{table_header}\n#{table_rows.join("\n")}\n\nFim da tabela.")

      expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
      with_rows = result.select { |chunk| chunk.include?('| Serviço ') }
      expect(with_rows.size).to be > 2
      expect(with_rows.drop(1)).to all(start_with("#{table_header}\n| Serviço "))
      expect(with_rows.flat_map { |chunk| chunk.lines(chomp: true) & table_rows }.uniq).to eq(table_rows)
    end

    describe 'a table cut by a page break' do
      let(:table_header) { "| Serviço | Detalhe | Preço |\n| --- | --- | --- |" }

      def rows(from, count)
        Array.new(count) { |index| "| Serviço #{from + index} | #{'detalhe ' * 6}| R$ #{100 + index} |" }
      end

      it 'repeats the header in the chunks of the part after the break' do
        before_break = rows(0, 12)
        after_break = rows(12, 12)

        result = chunks("Tabela:\n\n#{table_header}\n#{before_break.join("\n")}\n\n#{after_break.join("\n")}\n\nFim.")

        with_later_rows = result.select { |chunk| after_break.any? { |row| chunk.include?(row) } }
        expect(with_later_rows).not_to be_empty
        expect(with_later_rows).to all(include("#{table_header}\n"))
        expect(result).to all(satisfy { |chunk| chunk.length <= described_class::MAX_CHARS })
        expect(result.flat_map { |chunk| chunk.lines(chomp: true) & (before_break + after_break) }.uniq).to eq(before_break + after_break)
      end

      it 'does not take as a continuation rows with other columns, nor a new table with its own header' do
        other_columns = Array.new(12) { |index| "| Item #{index} | #{'nota ' * 10}|" }
        new_table = "| Dia | Abre | Fecha |\n| --- | --- | --- |\n#{Array.new(12) { |index| "| Dia #{index} | #{'9h ' * 10}| 18h |" }.join("\n")}"

        result = chunks("#{table_header}\n#{rows(0, 12).join("\n")}\n\n#{other_columns.join("\n")}\n\n#{new_table}")

        expect(result.select { |chunk| chunk.include?('| Item ') }).to all(satisfy { |chunk| chunk.exclude?('| Serviço | Detalhe') })
        expect(result.select { |chunk| chunk.include?('| Dia 1') }).to all(satisfy { |chunk| chunk.exclude?('| Serviço | Detalhe') })
      end
    end

    it 'does not repeat a header for lines that only look like a table, without a separator line' do
      lines = Array.new(30) { |index| "| item #{index} | #{'texto ' * 10}|" }

      result = chunks(lines.join("\n"))

      expect(result.size).to be > 1
      expect(result.drop(1)).to all(satisfy { |chunk| !chunk.start_with?("#{lines.first}\n") })
    end
  end

  it 'keeps at most MAX_CHUNKS chunks, logging the rest' do
    stub_const("#{described_class}::MAX_CHUNKS", 2)
    allow(Rails.logger).to receive(:warn)

    result = chunks(Array.new(4) { |index| paragraph("p#{index}", 1_000) }.join("\n\n"))

    expect(result.size).to eq(2)
    expect(Rails.logger).to have_received(:warn).with(/split into 4 chunks, kept 2/)
  end
end
