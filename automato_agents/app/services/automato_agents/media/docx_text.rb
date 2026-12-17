# The text of a DOCX (Word) file: the body paragraphs in order, with tabs, line breaks and table
# rows (cells separated by " | "). Headers, footers, comments, field codes, deleted and moved-away
# text (tracked changes) and the fallback copy Word keeps of text boxes (mc:Fallback) are left
# out. Reading stops at max_chars.
class AutomatoAgents::Media::DocxText
  DOCUMENT_PART = 'word/document.xml'.freeze
  WORD_NAMESPACE = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'.freeze
  MARKUP_COMPATIBILITY_NAMESPACE = 'http://schemas.openxmlformats.org/markup-compatibility/2006'.freeze
  CELL_SEPARATOR = ' | '.freeze

  include AutomatoAgents::Media::PartReader

  def initialize(package, max_chars:)
    @package = package
    @max_chars = max_chars
  end

  def text
    @text = +''
    @chars = 0
    @in_text = false
    @cell_depth = 0
    @skip_depth = 0
    @package.each_node(DOCUMENT_PART) do |node|
      read(node)
      break if @chars >= @max_chars
    end
    tidy(@text)
  end

  private

  # Counted as the text grows: String#length walks the whole string when it has accents.
  def append(text)
    @text << text
    @chars += text.length
  end

  def read_text(value)
    append(value) if @in_text && @skip_depth.zero?
  end

  def open_element(node)
    @skip_depth += 1 if skipped?(node)
    open_word_element(node.local_name) if word_element?(node)
  end

  def close_element(node)
    close_word_element(node.local_name) if word_element?(node)
    @skip_depth -= 1 if skipped?(node)
  end

  # Only WordprocessingML elements outside a skipped copy: text in drawings and shapes (DrawingML
  # a:t) is left out.
  def word_element?(node)
    node.namespace_uri == WORD_NAMESPACE && @skip_depth.zero?
  end

  def open_word_element(name)
    case name
    when 't' then @in_text = true
    when 'tab' then append("\t")
    when 'br', 'cr' then append("\n")
    when 'tc' then @cell_depth += 1
    end
  end

  def close_word_element(name)
    case name
    when 't' then @in_text = false
    when 'p' then end_paragraph
    when 'tc'
      @cell_depth -= 1
      append(CELL_SEPARATOR)
    when 'tr'
      @text.delete_suffix!(CELL_SEPARATOR)
      append("\n")
    end
  end

  # A text box is written twice (mc:Choice and mc:Fallback), and so is a moved paragraph under
  # tracked changes (w:moveFrom and w:moveTo): only one copy is read.
  def skipped?(node)
    (node.namespace_uri == MARKUP_COMPATIBILITY_NAMESPACE && node.local_name == 'Fallback') ||
      (node.namespace_uri == WORD_NAMESPACE && node.local_name == 'moveFrom')
  end

  # Inside a table a paragraph ends the cell's line only at the end of the row.
  def end_paragraph
    append(@cell_depth.positive? ? ' ' : "\n")
  end

  # Spaces around the cell separators and runs of blank lines are squeezed.
  def tidy(text)
    text.gsub(/ +\| +/, CELL_SEPARATOR).gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip.first(@max_chars)
  end
end
