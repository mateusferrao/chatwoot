require 'rails_helper'

RSpec.describe AutomatoAgents::Chatwoot::ReplyText do
  def messages(text)
    described_class.new(text).messages
  end

  it 'leaves a text without tables as it is' do
    expect(messages("Temos o **Plano Anual**.\n\n- item a\n- item b")).to eq(["Temos o **Plano Anual**.\n\n- item a\n- item b"])
  end

  it 'turns a markdown table into a list, one item per row with its column names' do
    text = "Nossos planos:\n\n| Plano | Preço |\n| --- | ---: |\n| Mensal | R$ 100 |\n| Anual |  |\n\nQual faz mais sentido?"

    expect(messages(text)).to eq(["Nossos planos:\n\n- Plano: Mensal; Preço: R$ 100\n- Plano: Anual\n\nQual faz mais sentido?"])
  end

  it 'keeps pipe lines that are not a table (no separator line)' do
    expect(messages('| isto não é tabela |')).to eq(['| isto não é tabela |'])
  end

  it 'splits a text above the WhatsApp limit at paragraph breaks, keeping the order' do
    first = 'a' * 3_000
    second = 'b' * 3_000

    expect(messages("#{first}\n\n#{second}")).to eq([first, second])
  end

  it 'splits a long paragraph at word breaks, each message within the limit' do
    text = Array.new(1_500) { |index| "palavra#{index}" }.join(' ')

    result = messages(text)

    expect(result.size).to be > 1
    expect(result).to all(satisfy { |message| message.length <= described_class::MAX_MESSAGE_CHARS })
    expect(result.join(' ')).to eq(text)
  end

  it 'cuts a text with no break at the limit' do
    expect(messages('x' * 5_000).map(&:length)).to eq([4_096, 904])
  end
end
