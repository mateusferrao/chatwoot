# The shared strings of an XLSX file, in order: text cells point to them by index. Each <si> is
# one string, in plain or rich text runs; phonetic hints (<rPh>) are left out. Each string keeps
# up to MAX_STRING_BYTES (beyond what a cell can add to the text), so many cells pointing to one
# huge string cannot multiply it.
class AutomatoAgents::Media::XlsxSharedStrings
  PART = 'xl/sharedStrings.xml'.freeze
  MAX_STRING_BYTES = AutomatoAgents::Media::Converter::MAX_TEXT_CHARS * AutomatoAgents::Media::PlainText::MAX_BYTES_A_CHAR

  include AutomatoAgents::Media::PartReader

  def self.read(package)
    reader = new
    package.each_node(PART) { |node| reader.read(node) }
    reader.strings
  end

  attr_reader :strings

  def initialize
    @strings = []
    @current = nil
    @in_text = false
    @in_phonetic = false
  end

  private

  def read_text(value)
    return unless @current && @in_text && !@in_phonetic && @current.bytesize < MAX_STRING_BYTES

    @current << value.byteslice(0, MAX_STRING_BYTES - @current.bytesize).scrub('')
  end

  def open_element(node)
    case node.local_name
    when 'si' then @current = +''
    when 't' then @in_text = true
    when 'rPh' then @in_phonetic = true
    end
  end

  def close_element(node)
    case node.local_name
    when 'si'
      @strings << @current.to_s
      @current = nil
    when 't' then @in_text = false
    when 'rPh' then @in_phonetic = false
    end
  end
end
