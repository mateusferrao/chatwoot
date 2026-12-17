# The text of an XLSX (Excel) file: each visible sheet under "Planilha: <name>", one line per
# non-empty row with the cells separated by " | " (empty cells keep their place, so columns line
# up with the header); a sheet without rows is left out. Cells show what Excel shows for the
# common types: shared and inline text, formula results, VERDADEIRO/FALSO, errors, numbers and
# dates (dd/mm/aaaa). Only the first MAX_COLUMNS columns are read, and reading stops at max_chars:
# every cell is cut to the characters still missing, so a row never builds more than that.
class AutomatoAgents::Media::XlsxText
  MAX_COLUMNS = 30
  CELL_SEPARATOR = ' | '.freeze
  EXCEL_EPOCH = Date.new(1899, 12, 30)
  EXCEL_1904_EPOCH = Date.new(1904, 1, 1)
  # Excel's 29/02/1900, a day that never was: the serials before it are one day later.
  LEAP_BUG_SERIAL = 60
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
    @chars = 0
    @workbook.sheets.each do |sheet|
      break if full?

      read_sheet(sheet)
    end
    @text.strip.first(@max_chars)
  end

  private

  # Counted as the text grows: String#length walks the whole string when it has accents.
  def append(text)
    @text << text
    @chars += text.length
  end

  def full?
    @chars >= @max_chars
  end

  def read_sheet(sheet)
    @sheet_title = "#{"\n" unless @text.empty?}Planilha: #{sheet.name}\n"
    @package.each_node(sheet.part) do |node|
      read(node)
      break if full?
    end
  end

  # An inline string is kept only up to the characters still missing.
  def read_text(value)
    @value << value if @value && @in_value && @value.length <= @max_chars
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

  # A cell without a (valid) reference follows the previous one.
  def start_cell(node)
    column = column_index(node.attribute('r')) || @next_column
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

  # The sheet title goes before its first row.
  def finish_row
    return if @row.blank?

    if @sheet_title
      append(@sheet_title)
      @sheet_title = nil
    end
    append((0..@row.keys.max).map { |column| cell_line_text(@row[column]) }.join(CELL_SEPARATOR) << "\n")
    @row = nil
  end

  def cell_line_text(text)
    text.to_s.first([@max_chars - @chars, 0].max).squish
  end

  # "AB12" → 27 (zero based); nil without column letters.
  def column_index(reference)
    letters = reference.to_s[/\A[A-Za-z]+/]
    return if letters.nil?

    letters.upcase.each_char.reduce(0) { |index, letter| (index * 26) + (letter.ord - 64) } - 1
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

    number == number.round ? number.to_i.to_s : format('%.15g', number)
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

    days += 1 if !@workbook.date1904? && days < LEAP_BUG_SERIAL
    date = ((@workbook.date1904? ? EXCEL_1904_EPOCH : EXCEL_EPOCH) + days).strftime('%d/%m/%Y')
    seconds.zero? ? date : "#{date} #{time}"
  end
end
