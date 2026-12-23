require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::CustomerText do
  let(:texts) do
    ['Oi, meu e-mail é Carla.Souza@Gmail.com', 'meu cpf é 123.456.789-09 e o telefone (11) 98765-4321', nil, 'não sei o outro']
  end
  let(:customer_text) { described_class.new(profile_name: 'Carla Souza') { texts } }

  it 'takes an e-mail the customer wrote, case ignored, and nothing else' do
    expect(customer_text.includes?('email', ' carla.souza@gmail.com ')).to be(true)
    expect(customer_text.includes?('email', 'nao_informado@exemplo.com')).to be(false)
    expect(customer_text.includes?('email', 'carla@gmail.com')).to be(false)
    expect(customer_text.includes?('email', '')).to be(false)
  end

  it 'compares e-mails without their spaces' do
    texts.replace(['é ana.souza@gmail. com, obrigada'])

    expect(customer_text.includes?('email', 'ana.souza@gmail.com')).to be(true)
    expect(customer_text.includes?('email', 'ana.souza@gmail. com')).to be(true)
  end

  it 'takes an e-mail only as a whole address, not the start nor the end of a longer one' do
    texts.replace(['carla@gmail.com.br ou joana@x.com. Obrigada'])

    expect(customer_text.includes?('email', 'carla@gmail.com')).to be(false)
    expect(customer_text.includes?('email', 'carla@gmail.com.br')).to be(true)
    expect(customer_text.includes?('email', 'ana@x.com')).to be(false)
    expect(customer_text.includes?('email', 'joana@x.com')).to be(true)
  end

  it 'compares a phone number or a CPF by its digits, with or without the country code' do
    expect(customer_text.includes?('cpf', '12345678909')).to be(true)
    expect(customer_text.includes?('phone', '+55 11 98765-4321')).to be(true)
    expect(customer_text.includes?('phone', '11912345678')).to be(false)
    expect(customer_text.includes?('cpf', '000.000.000-00')).to be(false)
  end

  it 'takes words without digits as written text, so their check can refuse them' do
    expect(customer_text.includes?('phone', 'não sei')).to be(true)
    expect(customer_text.includes?('cpf', 'nao_informado')).to be(false)
  end

  it 'takes a name whose words the customer wrote or are in the profile name' do
    expect(customer_text.includes?('name', 'Carla Souza')).to be(true)
    expect(customer_text.includes?('name', 'carla de souza')).to be(true)
    expect(customer_text.includes?('name', 'Carla Pereira')).to be(false)
  end

  it 'takes any value of another kind, without reading the texts' do
    unread = described_class.new { raise 'texts read' }

    expect(unread.includes?('text', 'qualquer coisa')).to be(true)
    expect(unread.includes?('choice', 'acesso')).to be(true)
  end
end
