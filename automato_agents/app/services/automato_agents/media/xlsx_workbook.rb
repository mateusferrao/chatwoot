# What an XLSX file says about its sheets, read once before them: the visible sheets in order
# (name and part, each part once, at most MAX_SHEETS), the shared strings the cells point to, the cell styles that hold dates and the
# date system. Read through AutomatoAgents::Media::OfficePackage, so each part is bounded.
class AutomatoAgents::Media::XlsxWorkbook
  WORKBOOK_PART = 'xl/workbook.xml'.freeze
  RELATIONSHIPS_PART = 'xl/_rels/workbook.xml.rels'.freeze
  HIDDEN_STATES = %w[hidden veryHidden].freeze
  MAX_SHEETS = 50
  PACKAGE = AutomatoAgents::Media::OfficePackage

  Sheet = Struct.new(:name, :part)

  attr_reader :sheets, :shared_strings

  def initialize(package)
    @package = package
    read_workbook
    @sheets = visible_sheets
    @shared_strings = AutomatoAgents::Media::XlsxSharedStrings.read(package)
    @date_styles = AutomatoAgents::Media::XlsxDateStyles.read(package)
  end

  # Whether the cell style (the "s" index of a cell) shows the number as a date.
  def date_style?(style_index)
    @date_styles.include?(style_index)
  end

  def date1904?
    @date1904
  end

  private

  def read_workbook
    @sheet_entries = []
    @date1904 = false
    @package.each_node(WORKBOOK_PART) do |node|
      next unless node.node_type == PACKAGE::ELEMENT

      case node.local_name
      # the relationship id (r:id, whatever the prefix) is keyed by its local name
      when 'sheet' then @sheet_entries << node.attributes.slice('name', 'state', 'id')
      when 'workbookPr' then @date1904 = %w[1 true].include?(node.attribute('date1904'))
      end
    end
  end

  def visible_sheets
    targets = relationship_targets
    sheets = @sheet_entries.reject { |entry| HIDDEN_STATES.include?(entry['state']) }.filter_map do |entry|
      target = targets[entry['id']]
      Sheet.new(entry['name'].to_s, part_path(target)) if target
    end
    sheets.uniq(&:part).first(MAX_SHEETS)
  end

  def relationship_targets
    targets = {}
    @package.each_node(RELATIONSHIPS_PART) do |node|
      targets[node.attribute('Id')] = node.attribute('Target') if node.node_type == PACKAGE::ELEMENT && node.local_name == 'Relationship'
    end
    targets
  end

  # Targets are relative to xl/ or absolute in the package ("/xl/worksheets/sheet1.xml").
  def part_path(target)
    Pathname.new('/xl').join(target).cleanpath.to_s.delete_prefix('/')
  end
end
