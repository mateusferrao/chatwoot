# Splits the text of a knowledge source into chunks of at most MAX_CHARS characters, cut between
# paragraphs, else between lines, else between words; only a word longer than a chunk is cut in
# the middle. A chunk starts with the last ~OVERLAP_CHARS characters of the previous one (from a
# word boundary), so a passage cut between two chunks keeps its context.
#
# Markdown tables (the PDF OCR writes "| a | b |" rows under a header and a "| --- | --- |" line):
# a chunk that starts in the middle of a table starts with its header and separator lines instead
# of the overlap, so the rows it carries still say what each column is. A table cut by a page break
# (a blank line between its rows) goes on in the next paragraph when that one starts with a "|" row
# of the same number of columns and has no header of its own.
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
  # A text too long for a piece is split between paragraphs, a paragraph too long between lines,
  # and a line too long between words.
  PARAGRAPH_BREAK = /\n[ \t]*\n\s*/
  WORD_BREAK = /[ \t]+/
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

    chunks = sheets? ? sheet_chunks : pack(text_pieces, limit: MAX_CHARS, overlap: true)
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
      pack(rows.flat_map { |row| word_pieces(row, limit, "\n") }, limit: limit, overlap: false)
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

  # The text whole when it fits a piece, else its paragraphs.
  def text_pieces
    return [Piece.new('', @text)] if @text.length <= MAX_PIECE_CHARS

    paragraph_pieces(@text.split(PARAGRAPH_BREAK).reject(&:blank?).map(&:strip))
  end

  # Each paragraph whole when it fits a piece, else its lines. heading is the one of the table the
  # previous paragraph ended in, which a paragraph going on with that table carries.
  def paragraph_pieces(paragraphs)
    heading = nil
    paragraphs.each_with_index.flat_map do |paragraph, index|
      lines = paragraph.split("\n").reject(&:blank?).map(&:strip)
      headings = table_headings(lines, continued_heading(heading, lines))
      heading = headings.last
      joiner = index.zero? ? '' : "\n\n"
      next [Piece.new(joiner, paragraph, headings.first)] if paragraph.length <= piece_limit(headings.first)

      line_pieces(lines, headings, joiner)
    end
  end

  # The lines of a paragraph too long for a piece, each table row with its heading.
  def line_pieces(lines, headings, joiner)
    lines.each_with_index.flat_map do |line, index|
      heading = headings[index]
      word_pieces(line, piece_limit(heading), index.zero? ? joiner : "\n").each { |piece| piece.heading = heading }
    end
  end

  # A line (or a sheet row) whole when it fits limit, else its words; only a word longer than limit
  # is cut in the middle.
  def word_pieces(line, limit, joiner)
    return [Piece.new(joiner, line)] if line.length <= limit

    line.split(WORD_BREAK).reject(&:blank?).each_with_index.flat_map do |word, index|
      word_joiner = index.zero? ? joiner : ' '
      word.length <= limit ? [Piece.new(word_joiner, word)] : cut_word(word, limit, word_joiner)
    end
  end

  # A piece that may start a chunk after a table heading leaves room for it.
  def piece_limit(heading)
    heading ? [MAX_PIECE_CHARS, MAX_CHARS - heading.length - 1].min : MAX_PIECE_CHARS
  end

  # For each line, the heading (header and separator lines, cut at MAX_HEADING_CHARS) of the
  # markdown table whose body it is in; nil for the other lines, the header and the separator
  # included. "|" lines without a separator line under the first are not a table. heading: of the
  # table the first lines go on with.
  def table_headings(lines, heading = nil)
    lines.each_with_index.map do |line, index|
      if index.positive? && line.match?(TABLE_SEPARATOR) && lines[index - 1].match?(TABLE_ROW)
        heading = cut_at_word("#{lines[index - 1]}\n#{line}", MAX_HEADING_CHARS)
        nil
      elsif line.match?(TABLE_ROW) && !lines[index + 1].to_s.match?(TABLE_SEPARATOR)
        heading
      else
        heading = nil
      end
    end
  end

  # heading, when the paragraph of lines goes on with its table: it starts with a "|" row of as
  # many columns as the table header, and not with a header of its own.
  def continued_heading(heading, lines)
    return if heading.nil? || !lines.first.match?(TABLE_ROW) || lines.second.to_s.match?(TABLE_SEPARATOR)

    heading if columns(lines.first) == columns(heading.lines.first)
  end

  def columns(row)
    row.strip.delete_prefix('|').delete_suffix('|').split('|', -1).size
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
