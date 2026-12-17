# The text of a DOCX (Word) file: the body paragraphs in order, with tabs, line breaks and table
# rows (cells separated by " | "). Headers, footers, comments, field codes and deleted text
# (tracked changes) are left out. Reading stops at max_chars.
class AutomatoAgents::Media::DocxText
  DOCUMENT_PART = 'word/document.xml'.freeze
  WORD_NAMESPACE = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'.freeze
  CELL_SEPARATOR = ' | '.freeze

  include AutomatoAgents::Media::PartReader

  def initialize(package, max_chars:)
    @package = package
    @max_chars = max_chars
  end

  def text
    @text = +''
    @in_text = false
    @cell_depth = 0
    @package.each_node(DOCUMENT_PART) do |node|
      read(node)
      break if @text.length >= @max_chars
    end
    tidy(@text)
  end

  private

  def read_text(value)
    @text << value if @in_text
  end

  # Only WordprocessingML elements: text in drawings and shapes (DrawingML a:t) is left out.
  def open_element(node)
    return unless node.namespace_uri == WORD_NAMESPACE

    case node.local_name
    when 't' then @in_text = true
    when 'tab' then @text << "\t"
    when 'br', 'cr' then @text << "\n"
    when 'tc' then @cell_depth += 1
    end
  end

  def close_element(node)
    return unless node.namespace_uri == WORD_NAMESPACE

    case node.local_name
    when 't' then @in_text = false
    when 'p' then end_paragraph
    when 'tc'
      @cell_depth -= 1
      @text << CELL_SEPARATOR
    when 'tr'
      @text.delete_suffix!(CELL_SEPARATOR)
      @text << "\n"
    end
  end

  # Inside a table a paragraph ends the cell's line only at the end of the row.
  def end_paragraph
    @text << (@cell_depth.positive? ? ' ' : "\n")
  end

  # Spaces around the cell separators and runs of blank lines are squeezed.
  def tidy(text)
    text.gsub(/ +\| +/, CELL_SEPARATOR).gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip.first(@max_chars)
  end
end
