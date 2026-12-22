require 'rails_helper'

RSpec.describe AutomatoAgents::Media::OfficePackage do
  def zip(parts)
    Zip::OutputStream.write_buffer do |stream|
      parts.each do |name, content|
        stream.put_next_entry(name)
        stream.write(content)
      end
    end.string
  end

  def names(package, part)
    names = []
    package.each_node(part) { |node| names << node.local_name if node.node_type == Nokogiri::XML::Reader::TYPE_ELEMENT }
    names
  end

  it 'reads the elements of a part and nothing of a missing one' do
    package = described_class.new(zip('a.xml' => '<a><b/><c>texto</c></a>'))

    expect(names(package, 'a.xml')).to eq(%w[a b c])
    expect(names(package, 'missing.xml')).to eq([])
  end

  it 'refuses a package with too many entries' do
    stub_const("#{described_class}::MAX_ENTRIES", 2)

    expect { described_class.new(zip('a.xml' => '<a/>', 'b.xml' => '<b/>', 'c.xml' => '<c/>')) }
      .to raise_error(described_class::InvalidError)
  end

  it 'reads only the beginning of a part that inflates past the limit' do
    stub_const("#{described_class}::MAX_PART_BYTES", 200)
    package = described_class.new(zip('big.xml' => "<a>#{'<b/>' * 10}#{'x' * 5_000_000}</a>"))

    expect(names(package, 'big.xml')).to eq(['a'] + (['b'] * 10))
  end

  it 'stops reading parts once the whole file budget is spent' do
    stub_const("#{described_class}::MAX_TOTAL_BYTES", 300)
    package = described_class.new(zip('a.xml' => "<a>#{'<b/>' * 50}</a>", 'c.xml' => "<c>#{'<d/>' * 50}</c>", 'e.xml' => '<e/>'))

    expect(names(package, 'a.xml').size).to eq(51)
    expect(names(package, 'c.xml')).to eq(['c'] + (['d'] * 22))
    expect(names(package, 'e.xml')).to eq([])
  end

  it 'raises on malformed XML within the limit' do
    package = described_class.new(zip('bad.xml' => '<a><b></a>'))

    expect { names(package, 'bad.xml') }.to raise_error(Nokogiri::XML::SyntaxError)
  end

  it 'refuses a part that inflates past the size its headers declare' do
    bytes = zip('a.xml' => "<a>#{'x' * 1_000}</a>")
    declared_size = [10].pack('V')
    # uncompressed size: offset 22 of the local header, 24 of the central directory header
    bytes[bytes.index("PK\x03\x04".b) + 22, 4] = declared_size
    bytes[bytes.index("PK\x01\x02".b) + 24, 4] = declared_size
    package = described_class.new(bytes)

    expect { names(package, 'a.xml') }.to raise_error(Zip::EntrySizeError)
  end

  it 'raises on a file that is not a zip' do
    expect { described_class.new('not a zip at all') }.to raise_error(Zip::Error)
  end
end
