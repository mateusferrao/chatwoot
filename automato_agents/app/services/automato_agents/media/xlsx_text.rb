# The text of an XLSX (Excel) file: each visible sheet under "Planilha: <name>", one line per
# non-empty row with the cells separated by " | " (empty cells keep their place, so columns line
# up with the header). Cells show what Excel shows for the common types: shared and inline text,
# formula results, VERDADEIRO/FALSO, errors, numbers and dates (dd/mm/aaaa). Only the first
# MAX_COLUMNS columns are read, and reading stops at max_chars.
class AutomatoAgents::Media::XlsxText
  MAX_COLUMNS = 30
  CELL_SEPARATOR = ' | '.freeze
  EXCEL_EPOCH = Date.new(1899, 12, 30)
  EXCEL_1904_EPOCH = Date.new(1904, 1, 1)
  SECONDS_A_DAY = 86_400
  # 31/12/9999, the last date Excel shows.
  MAX_DATE_SERIAL = 2_958_465

  include AutomatoAgents::Media::PartReader

  def initialize(package, max_chars:)
    @package = package
    @max_chars = max_chars
  end

  def text
    @workbook = AutomatoAgents::Media::XlsxWorkbook.new(@package)
    @text = +''
    @workbook.sheets.each do |sheet|
      break if full?

      read_sheet(sheet)
    end
    @text.strip.first(@max_chars)
  end

  private

  def full?
    @text.length >= @max_chars
  end

  def read_sheet(sheet)
    @text << "\n" unless @text.empty?
    @text << "Planilha: #{sheet.name}\n"
    @package.each_node(sheet.part) do |node|
      read(node)
      break if full?
    end
  end

  def read_text(value)
    @value << value if @value && @in_value
  end

  def open_element(node)
    case node.local_name
    when 'row' then start_row
    when 'c' then start_cell(node)
    when 'v', 't' then @in_value = true
    end
  end

  def close_element(node)
    case node.local_name
    when 'v', 't' then @in_value = false
    when 'c' then finish_cell
    when 'row' then finish_row
    end
  end

  def start_row
    @row = {}
    @next_column = 0
  end

  # A cell without a reference follows the previous one.
  def start_cell(node)
    column = node.attribute('r') ? column_index(node.attribute('r')) : @next_column
    @next_column = column + 1
    @cell = { column: column, type: node.attribute('t'), style: node.attribute('s').to_i }
    @value = +''
  end

  def finish_cell
    return if @cell.nil? || @row.nil?

    @row[@cell[:column]] = cell_text(@cell, @value.to_s) if @cell[:column] < MAX_COLUMNS && @value.present?
    @cell = nil
    @value = nil
  end

  def finish_row
    return if @row.blank?

    @text << (0..@row.keys.max).map { |column| @row[column].to_s.squish }.join(CELL_SEPARATOR) << "\n"
    @row = nil
  end

  # "AB12" → 27 (zero based).
  def column_index(reference)
    reference[/\A[A-Z]+/].to_s.each_char.reduce(0) { |index, letter| (index * 26) + (letter.ord - 64) } - 1
  end

  def cell_text(cell, value)
    case cell[:type]
    when 's' then @workbook.shared_strings[value.to_i].to_s
    when 'b' then value == '1' ? 'VERDADEIRO' : 'FALSO'
    when 'str', 'inlineStr', 'e' then value
    else number_text(value, cell[:style])
    end
  end

  def number_text(value, style)
    number = Float(value, exception: false)
    return value if number.nil? || !number.finite?
    return date_text(number) if @workbook.date_style?(style) && number.between?(0, MAX_DATE_SERIAL)

    number == number.round ? number.to_i.to_s : number.round(6).to_s
  end

  # Excel keeps dates as days since its epoch, the time as the fraction of the day.
  def date_text(serial)
    days = serial.floor
    seconds = ((serial - days) * SECONDS_A_DAY).round
    # rounded up to the next midnight
    if seconds == SECONDS_A_DAY
      days += 1
      seconds = 0
    end
    time = Time.at(seconds).utc.strftime('%H:%M')
    return time if days.zero?

    date = ((@workbook.date1904? ? EXCEL_1904_EPOCH : EXCEL_EPOCH) + days).strftime('%d/%m/%Y')
    seconds.zero? ? date : "#{date} #{time}"
  end
end
