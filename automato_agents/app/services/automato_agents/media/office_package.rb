# An Office Open XML file (DOCX, XLSX) sent by a customer: a zip of XML parts. Its parts are
# streamed, inflated and parsed a little at a time, and bounded for a file sent by anyone: the
# number of entries, the bytes inflated of each part and of the whole file (which also bounds the
# parsing time, at most ~0.6 s a MB, for XML made of millions of tiny nodes) and the XML parser
# options (no network, no entity substitution).
class AutomatoAgents::Media::OfficePackage
  MAX_ENTRIES = 1_000
  MAX_PART_BYTES = 10.megabytes
  MAX_TOTAL_BYTES = 15.megabytes
  # No network access and no DTD loading or entity substitution (the strict defaults otherwise).
  PARSE_OPTIONS = Nokogiri::XML::ParseOptions::STRICT | Nokogiri::XML::ParseOptions::NONET
  # The node types the readers of the parts look at.
  ELEMENT = Nokogiri::XML::Reader::TYPE_ELEMENT
  END_ELEMENT = Nokogiri::XML::Reader::TYPE_END_ELEMENT
  TEXT_NODES = [
    Nokogiri::XML::Reader::TYPE_TEXT, Nokogiri::XML::Reader::TYPE_SIGNIFICANT_WHITESPACE, Nokogiri::XML::Reader::TYPE_CDATA
  ].freeze

  class InvalidError < StandardError
  end

  # zip: the file (an IO, such as the downloaded blob) or its bytes.
  def initialize(zip)
    @zip = Zip::File.open_buffer(zip)
    raise InvalidError, "over #{MAX_ENTRIES} entries" if @zip.size > MAX_ENTRIES

    @remaining_bytes = MAX_TOTAL_BYTES
  end

  # Yields each node of the part (a Nokogiri::XML::Reader node); does nothing when the package
  # has no such part, or once the whole file budget is spent. A part cut at MAX_PART_BYTES (or at
  # what is left of MAX_TOTAL_BYTES) ends where it was cut. The caller may break out once it has
  # read enough.
  def each_node(name, &)
    entry = @zip.find_entry(name)
    return if entry.nil? || @remaining_bytes <= 0

    entry.get_input_stream do |stream|
      capped = AutomatoAgents::Media::CappedStream.new(stream, [MAX_PART_BYTES, @remaining_bytes].min)
      begin
        read_nodes(capped, &)
      ensure
        @remaining_bytes -= capped.read_bytes
      end
    end
  end

  private

  def read_nodes(stream, &)
    Nokogiri::XML::Reader.from_io(stream, nil, nil, PARSE_OPTIONS).each(&)
  rescue Nokogiri::XML::SyntaxError
    # the zip entry is damaged, or inflates past its declared size
    raise stream.error if stream.error
    # the cut part ends in the middle of the XML
    raise unless stream.exhausted?
  end
end
