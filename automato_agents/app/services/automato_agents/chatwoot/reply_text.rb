# The agent text as the customer gets it on WhatsApp. Chatwoot already turns markdown into
# WhatsApp formatting when sending (Messages::MarkdownRendererService: bold, italic, lists, links),
# but not tables, which would reach the customer as raw "| --- |" lines, nor texts above the
# WhatsApp limit, which the provider refuses. So:
# - each markdown table becomes a list, one item per row with its "column: value" pairs;
# - a text above MAX_MESSAGE_CHARS goes in several messages, cut at paragraph, line or word
#   breaks. Each one is a message of its own, sent by its own job, so they could reach the customer
#   out of order: rare by design, as the version response limit keeps answers far shorter.
class AutomatoAgents::Chatwoot::ReplyText
  # The WhatsApp Cloud API limit of a text message body.
  MAX_MESSAGE_CHARS = 4_096
  TABLE_ROW = /\A\s*\|.*\|\s*\z/
  TABLE_SEPARATOR = /\A\s*\|(\s*:?-+:?\s*\|)+\s*\z/

  def initialize(text)
    @text = text.to_s
  end

  # The messages to send, in order.
  def messages
    split(without_tables.strip)
  end

  private

  def without_tables
    lines = @text.lines(chomp: true)
    output = []
    index = 0
    while index < lines.size
      if table_start?(lines, index)
        rows, index = table_rows(lines, index)
        output.concat(rows)
      else
        output << lines[index]
        index += 1
      end
    end
    output.join("\n")
  end

  def table_start?(lines, index)
    lines[index].match?(TABLE_ROW) && lines[index + 1].to_s.match?(TABLE_SEPARATOR)
  end

  # The list items of the table starting at index, and the index after it.
  def table_rows(lines, index)
    headers = cells(lines[index])
    index += 2
    rows = []
    while index < lines.size && lines[index].match?(TABLE_ROW)
      rows << list_item(headers, cells(lines[index]))
      index += 1
    end
    [rows.compact, index]
  end

  def cells(line)
    line.strip.delete_prefix('|').delete_suffix('|').split('|').map(&:strip)
  end

  # "- Plano: Anual; Preço: R$ 1.000", leaving out empty cells; nil for an empty row.
  def list_item(headers, values)
    pairs = values.each_with_index.filter_map do |value, position|
      next if value.empty?

      header = headers[position].to_s
      header.empty? ? value : "#{header}: #{value}"
    end
    "- #{pairs.join('; ')}" if pairs.any?
  end

  def split(text)
    return [text] if text.length <= MAX_MESSAGE_CHARS

    messages = []
    rest = text
    while rest.length > MAX_MESSAGE_CHARS
      cut = cut_position(rest)
      messages << rest[0...cut].strip
      rest = rest[cut..].strip
    end
    messages << rest
    messages.reject(&:empty?)
  end

  # The last paragraph, line or word break within the limit; the limit itself when there is none.
  def cut_position(text)
    window = text[0...MAX_MESSAGE_CHARS]
    ["\n\n", "\n", ' '].each do |separator|
      position = window.rindex(separator)
      return position if position&.positive?
    end
    MAX_MESSAGE_CHARS
  end
end
