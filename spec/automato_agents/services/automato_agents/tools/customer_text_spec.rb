require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::CustomerText do
  let(:customer_text) do
    described_class.new(
      ['Oi, meu e-mail é Carla.Souza@Gmail.com', 'meu cpf é 123.456.789-09 e o telefone (11) 98765-4321', nil, 'não sei o outro'],
      profile_name: 'Carla Souza'
    )
  end

  it 'takes an e-mail the customer wrote, case ignored, and nothing else' do
    expect(customer_text.includes?('email', ' carla.souza@gmail.com ')).to be(true)
    expect(customer_text.includes?('email', 'nao_informado@exemplo.com')).to be(false)
    expect(customer_text.includes?('email', 'carla@gmail.com')).to be(false)
    expect(customer_text.includes?('email', '')).to be(false)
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

  it 'takes any value of another kind' do
    expect(customer_text.includes?('text', 'qualquer coisa')).to be(true)
    expect(customer_text.includes?('choice', 'acesso')).to be(true)
  end
end
