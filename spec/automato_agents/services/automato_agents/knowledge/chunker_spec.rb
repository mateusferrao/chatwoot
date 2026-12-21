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

  it 'keeps at most MAX_CHUNKS chunks, logging the rest' do
    stub_const("#{described_class}::MAX_CHUNKS", 2)
    allow(Rails.logger).to receive(:warn)

    result = chunks(Array.new(4) { |index| paragraph("p#{index}", 1_000) }.join("\n\n"))

    expect(result.size).to eq(2)
    expect(Rails.logger).to have_received(:warn).with(/split into 4 chunks, kept 2/)
  end
end
