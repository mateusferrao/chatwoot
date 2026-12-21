# Splits the text of a knowledge source into chunks of at most MAX_CHARS characters, cut between
# paragraphs, else between lines, else between words; only a word longer than a chunk is cut in
# the middle. A chunk starts with the last ~OVERLAP_CHARS characters of the previous one (from a
# word boundary), so a passage cut between two chunks keeps its context.
#
# Markdown tables (the PDF OCR writes "| a | b |" rows under a header and a "| --- | --- |" line):
# a chunk that starts in the middle of a table starts with its header and separator lines instead
# of the overlap, so the rows it carries still say what each column is.
#
# Spreadsheets (the text of Media::XlsxText): every chunk of a sheet starts with its
# "Planilha: <name>" line and the line after it (the header), so a chunk with "Botox | 1200" knows
# what each column is. Rows are never cut between chunks (unless a row is longer than a chunk), so
# sheets need no overlap: it would only repeat rows.
#
# At most MAX_CHUNKS chunks; the rest is dropped and logged.
class AutomatoAgents::Knowledge::Chunker
  MAX_CHARS = 1_200
  OVERLAP_CHARS = 200
  MAX_CHUNKS = 2_000
  # A piece is joined to the overlap by up to 2 characters ("\n\n"), and still fits a chunk.
  MAX_PIECE_CHARS = MAX_CHARS - OVERLAP_CHARS - 2
  # The heading repeated in every chunk of a sheet or a table (the sheet name and header, or the
  # table header and separator lines) is cut here, so rows still fit.
  MAX_HEADING_CHARS = 400
  SHEET_TITLE = 'Planilha: '.freeze
  # Where a text too long for a piece is split, in order, and how its parts are joined again.
  SPLITS = [[/\n[ \t]*\n\s*/, "\n\n"], [/\n/, "\n"], [/[ \t]+/, ' ']].freeze
  TABLE_ROW = /\A\|/
  TABLE_SEPARATOR = /\A\|[ \t:|-]*-{3,}[ \t:|-]*\z/

  # A part of the text that fits a chunk, how it is joined to the part before it and, for a table
  # row, the table heading a chunk starting with it repeats.
  Piece = Struct.new(:joiner, :text, :heading)

  def initialize(text, spreadsheet: false)
    @text = text.to_s.strip
    @spreadsheet = spreadsheet
  end

  def chunks
    return [] if @text.empty?

    chunks = sheets? ? sheet_chunks : pack(pieces(@text, MAX_PIECE_CHARS), limit: MAX_CHARS, overlap: true)
    return chunks if chunks.size <= MAX_CHUNKS

    Rails.logger.warn("[AutomatoAgents] knowledge text split into #{chunks.size} chunks, kept #{MAX_CHUNKS}")
    chunks.first(MAX_CHUNKS)
  end

  private

  def sheets?
    @spreadsheet && @text.start_with?(SHEET_TITLE)
  end

  def sheet_chunks
    sheets.flat_map do |heading, rows|
      heading = cut_at_word(heading, MAX_HEADING_CHARS)
      next [heading] if rows.empty?

      limit = MAX_CHARS - heading.length - 1
      pack(rows.flat_map { |row| pieces(row, limit, joiner: "\n", level: 2) }, limit: limit, overlap: false)
        .map { |body| "#{heading}\n#{body}" }
    end
  end

  # [heading, rows] of each sheet: the heading is the title line and the header line. Media::XlsxText
  # puts a blank line before each sheet title and never writes a blank row, so a row whose first
  # cell starts with "Planilha: " is still a row.
  def sheets
    @text.split(/\n[ \t]*\n/).each_with_object([]) do |block, sheets|
      lines = block.split("\n").reject(&:blank?)
      if sheets.empty? || lines.first&.start_with?(SHEET_TITLE)
        sheets << [lines.first(2).join("\n"), lines.drop(2)]
      else
        sheets.last[1].concat(lines)
      end
    end
  end

  # Splits text into pieces of at most limit characters, at the first split level that has one,
  # going deeper for the parts still too long.
  def pieces(text, limit, joiner: '', level: 0)
    return [Piece.new(joiner, text)] if text.length <= limit

    pattern, inner_joiner = SPLITS[level]
    return cut_word(text, limit, joiner) if pattern.nil?

    parts = text.split(pattern).reject(&:blank?).map(&:strip)
    inner_joiner == "\n" ? line_pieces(parts, limit, joiner) : part_pieces(parts, limit, joiner, inner_joiner, level + 1)
  end

  # The pieces of the paragraphs or words of a text too long for a piece.
  def part_pieces(parts, limit, joiner, inner_joiner, level)
    parts.each_with_index.flat_map do |part, index|
      pieces(part, limit, joiner: index.zero? ? joiner : inner_joiner, level: level)
    end
  end

  # The lines of a paragraph too long for a piece. The rows of a markdown table carry its heading,
  # and are cut so a chunk that starts with the heading still fits.
  def line_pieces(lines, limit, joiner)
    headings = table_headings(lines)
    lines.each_with_index.flat_map do |line, index|
      heading = headings[index] && cut_at_word(headings[index], MAX_HEADING_CHARS)
      line_limit = heading ? [limit, MAX_CHARS - heading.length - 1].min : limit
      pieces(line, line_limit, joiner: index.zero? ? joiner : "\n", level: 2).each { |piece| piece.heading = heading }
    end
  end

  # For each line, the header and separator lines of the markdown table whose body it is in; nil
  # for the other lines, the header and the separator included. "|" lines without a separator
  # line under the first are not a table.
  def table_headings(lines)
    heading = nil
    lines.each_with_index.map do |line, index|
      if index.positive? && line.match?(TABLE_SEPARATOR) && lines[index - 1].match?(TABLE_ROW)
        heading = "#{lines[index - 1]}\n#{line}"
        nil
      elsif line.match?(TABLE_ROW) && !lines[index + 1].to_s.match?(TABLE_SEPARATOR)
        heading
      else
        heading = nil
      end
    end
  end

  # A word longer than a piece, cut every limit characters.
  def cut_word(word, limit, joiner)
    word.scan(/.{1,#{limit}}/m).each_with_index.map { |part, index| Piece.new(index.zero? ? joiner : '', part) }
  end

  # Joins pieces into chunks of at most limit characters.
  def pack(pieces, limit:, overlap:)
    chunks = []
    pieces.each do |piece|
      current = chunks.last
      if current && current.length + piece.joiner.length + piece.text.length <= limit
        current << piece.joiner << piece.text
      else
        chunks << new_chunk(current, piece, overlap)
      end
    end
    chunks
  end

  # A chunk starting with piece: after the table heading for a table row, otherwise after the
  # overlap of the previous chunk (when overlapping).
  def new_chunk(previous, piece, overlap)
    return "#{piece.heading}\n#{piece.text}" if piece.heading

    start = overlap ? overlap_of(previous) : ''
    start.empty? ? piece.text.dup : "#{start}#{piece.joiner}#{piece.text}"
  end

  # The end of a chunk, from the first word boundary of its last OVERLAP_CHARS characters ('' for
  # no chunk).
  def overlap_of(chunk)
    return chunk.to_s if chunk.to_s.length <= OVERLAP_CHARS

    boundary = chunk.index(/\s/, chunk.length - OVERLAP_CHARS)
    boundary ? chunk[boundary..].lstrip : ''
  end

  def cut_at_word(text, max_chars)
    return text if text.length <= max_chars

    cut = text.first(max_chars)
    boundary = cut.rindex(/\s/)
    boundary ? cut[0...boundary] : cut
  end
end
