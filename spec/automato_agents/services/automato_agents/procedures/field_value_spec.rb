require 'rails_helper'

RSpec.describe AutomatoAgents::Procedures::FieldValue do
  def field(type, **attributes)
    data = { 'key' => 'campo', 'label' => 'Campo', 'question' => 'Qual?', 'type' => type }
    AutomatoAgents::ProcedureField.new(data.merge(attributes.stringify_keys))
  end

  def check(type, raw, **attributes)
    described_class.new(field(type, **attributes)).check(raw)
  end

  describe 'email' do
    it 'keeps a valid e-mail in lowercase' do
      expect(check('email', '  Ana.Souza@Exemplo.COM ')).to have_attributes(valid?: true, value: 'ana.souza@exemplo.com')
    end

    ['ana', 'ana@', 'ana souza@exemplo.com', '', 'ana@exemplo'].each do |raw|
      it "refuses #{raw.inspect}" do
        expect(check('email', raw)).not_to be_valid
      end
    end
  end

  describe 'phone (Brazil)' do
    {
      '(11) 98765-4321' => '+5511987654321',
      '+55 11 98765 4321' => '+5511987654321',
      '5511987654321' => '+5511987654321',
      '31 3333-4444' => '+553133334444'
    }.each do |raw, value|
      it "normalizes #{raw.inspect} to #{value}" do
        expect(check('phone', raw)).to have_attributes(valid?: true, value: value)
      end
    end

    {
      'without the area code' => '98765-4321',
      'with an area code with zero' => '(01) 98765-4321',
      'a mobile number not starting with 9' => '11 88765-4321',
      'too many digits' => '11 987654-43210',
      'letters' => 'meu número é 11 98765-4321'
    }.each do |case_name, raw|
      it "refuses a number #{case_name}" do
        expect(check('phone', raw)).not_to be_valid
      end
    end
  end

  describe 'cpf' do
    it 'keeps a CPF whose check digits match, formatted' do
      expect(check('cpf', '52998224725')).to have_attributes(valid?: true, value: '529.982.247-25')
      expect(check('cpf', '529.982.247-25')).to have_attributes(valid?: true, value: '529.982.247-25')
    end

    it 'refuses a wrong check digit, all the same digit, a wrong length and letters' do
      expect(check('cpf', '529.982.247-24').error).to include('dígitos verificadores')
      expect(check('cpf', '111.111.111-11')).not_to be_valid
      expect(check('cpf', '5299822472').error).to include('11 dígitos')
      expect(check('cpf', 'cpf 52998224725')).not_to be_valid
    end
  end

  describe 'text' do
    it 'keeps one line up to the limit of the field' do
      expect(check('text', "  Não consigo\n entrar  ", max_chars: 20)).to have_attributes(valid?: true, value: 'Não consigo entrar')
    end

    it 'cuts a text over the limit (500 by default) there, ending in an ellipsis, and marks it truncated' do
      expect(check('text', 'a' * 21, max_chars: 20)).to have_attributes(valid?: true, value: "#{'a' * 19}…", truncated: true)
      expect(check('text', 'a' * 501).value.length).to eq(500)
      expect(check('text', 'a' * 20, max_chars: 20)).to have_attributes(value: 'a' * 20, truncated: nil)
    end

    it 'refuses a blank text' do
      expect(check('text', '   ')).not_to be_valid
    end
  end

  describe 'choice' do
    let(:options) { [{ 'value' => 'cancelamento', 'label' => 'Cancelamento ou reembolso' }, { 'value' => 'conteudo', 'label' => 'Conteúdo' }] }

    it 'takes the option by its value or its label, ignoring case and accents, and keeps the value' do
      expect(check('choice', 'cancelamento', options: options).value).to eq('cancelamento')
      expect(check('choice', 'cancelamento ou REEMBOLSO', options: options).value).to eq('cancelamento')
      expect(check('choice', 'Conteudo', options: options).value).to eq('conteudo')
    end

    it 'refuses a value out of the options, telling them' do
      expect(check('choice', 'financeiro', options: options).error).to include('cancelamento (Cancelamento ou reembolso), conteudo (Conteúdo)')
    end
  end

  it 'refuses a value that is not a string nor a number' do
    expect(check('text', ['a'])).not_to be_valid
    expect(check('text', nil)).not_to be_valid
  end
end
