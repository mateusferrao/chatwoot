require 'rails_helper'

RSpec.describe AutomatoAgents::Media::PlainText do
  def blob(content)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(content), filename: 'texto.txt', content_type: 'text/plain')
  end

  it 'reads UTF-8 and falls back to Windows-1252, dropping NUL bytes' do
    expect(described_class.read(blob("Preço\u0000"), max_chars: 100)).to eq('Preço')
    expect(described_class.read(blob("Pre\xE7o".b), max_chars: 100)).to eq('Preço')
  end

  it 'keeps reading UTF-8 when the read ends in the middle of a character' do
    # 3 characters read as 12 bytes: the 12th byte is the first one of "ç"
    content = "#{'a' * 11}çãoçãoção"

    expect(described_class.read(blob(content), max_chars: 3)).to eq('aaa')
    expect(described_class.read(blob("aaaaaaaaaaaç#{'x' * 10}"), max_chars: 12)).to eq("#{'a' * 11}ç")
  end
end
