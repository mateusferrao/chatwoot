# The shared strings of an XLSX file, in order: text cells point to them by index. Each <si> is
# one string, in plain or rich text runs; phonetic hints (<rPh>) are left out.
class AutomatoAgents::Media::XlsxSharedStrings
  PART = 'xl/sharedStrings.xml'.freeze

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
    @current << value if @current && @in_text && !@in_phonetic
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
