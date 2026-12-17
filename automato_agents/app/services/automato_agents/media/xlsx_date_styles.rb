# Which cell styles of an XLSX file show numbers as dates: the positions in <cellXfs> (the "s"
# index of a cell) whose number format is one of Excel's built-in date formats or a custom one
# with date codes.
class AutomatoAgents::Media::XlsxDateStyles
  PART = 'xl/styles.xml'.freeze
  # Excel's built-in number formats that show dates or times.
  DATE_FORMAT_IDS = [*14..22, *45..47].to_set.freeze
  PACKAGE = AutomatoAgents::Media::OfficePackage

  def self.read(package)
    reader = new
    package.each_node(PART) { |node| reader.read(node) }
    reader.styles
  end

  attr_reader :styles

  def initialize
    @styles = Set.new
    @custom_date_formats = Set.new
    @in_cell_formats = false
    @index = 0
  end

  # Formats are declared (<numFmts>) before the cell styles that use them (<cellXfs>).
  def read(node)
    case node.node_type
    when PACKAGE::ELEMENT then open_element(node)
    when PACKAGE::END_ELEMENT then @in_cell_formats = false if node.local_name == 'cellXfs'
    end
  end

  private

  def open_element(node)
    case node.local_name
    when 'numFmt' then @custom_date_formats << node.attribute('numFmtId').to_i if date_code?(node.attribute('formatCode'))
    when 'cellXfs' then @in_cell_formats = !node.empty_element?
    when 'xf' then add_cell_style(node.attribute('numFmtId').to_i) if @in_cell_formats
    end
  end

  def add_cell_style(format_id)
    @styles << @index if DATE_FORMAT_IDS.include?(format_id) || @custom_date_formats.include?(format_id)
    @index += 1
  end

  # A custom format is a date when, without its quoted literals, escapes and [..] sections
  # (colors, locales, elapsed time), it still has day, month, year, hour or second codes.
  def date_code?(code)
    code.to_s.gsub(/"[^"]*"/, '').gsub(/\\./, '').gsub(/\[[^\]]*\]/, '').match?(/[dmyhs]/i)
  end
end
