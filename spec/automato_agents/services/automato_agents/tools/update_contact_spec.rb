require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::UpdateContact do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:contact) { create(:contact, account: account, name: 'Ana Perfil', email: nil, phone_number: '+5511999990000') }
  let(:conversation) { create(:conversation, account: account, contact: contact) }
  let(:run) { AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: Time.current) }
  let(:fields) { %w[email name] }
  let(:config) { AutomatoAgents::AgentTools.new('update_contact' => { 'enabled' => true, 'fields' => fields }) }
  # what the customer wrote in the conversation
  let(:customer_text) { AutomatoAgents::Tools::CustomerText.new(profile_name: contact.name) { ['meu e-mail é ana@exemplo.com', 'sou a Ana Souza'] } }
  let(:tool) { described_class.new(run: run, conversation: conversation, simulated: false, config: config, customer_text: customer_text) }

  before do
    # the team answers the conversation (Run#still_served?, checked before each action)
    allow(run).to receive(:still_served?).and_return(true)
  end

  def call_tool(arguments)
    tool.execute(nil, **arguments)
  end

  def last_step
    run.steps.where(kind: 'tool_call').order(:id).last
  end

  it 'is offered to the model by its pt-BR name, with the allowed fields in the parameter description' do
    expect(tool.name).to eq('atualizar_contato')
    expect(tool.parameters_schema).to eq(
      'type' => 'object',
      'properties' => {
        'campo' => { 'type' => 'string', 'description' => 'Um destes campos, escrito exatamente assim: email, nome.' },
        'valor' => {
          'type' => 'string',
          'description' => 'O valor, como o cliente escreveu: para email, um endereço de e-mail (ex.: nome@exemplo.com); ' \
                           'para nome, um nome de até 100 caracteres.'
        }
      },
      'required' => %w[campo valor],
      'additionalProperties' => false
    )
  end

  it 'saves a new e-mail on the contact of the conversation, in lowercase, and records the call' do
    expect(call_tool(campo: 'email', valor: ' Ana@Exemplo.com ')).to eq('E-mail atualizado.')

    expect(contact.reload).to have_attributes(email: 'ana@exemplo.com', name: 'Ana Perfil', phone_number: '+5511999990000')
    expect(last_step).to have_attributes(
      name: 'atualizar_contato', input: { 'campo' => 'email', 'valor' => ' Ana@Exemplo.com ' },
      output: { 'status' => 'updated', 'field' => 'email', 'value' => 'ana@exemplo.com' }
    )
  end

  it 'saves the name' do
    expect(call_tool(campo: 'nome', valor: '  Ana   Souza ')).to eq('Nome atualizado.')

    expect(contact.reload.name).to eq('Ana Souza')
    expect(last_step.output).to eq('status' => 'updated', 'field' => 'name', 'value' => 'Ana Souza')
  end

  it 'does not save nor merge an e-mail of another contact of the account, telling the model nothing of that contact' do
    other = create(:contact, account: account, name: 'Beatriz Outra', email: 'ana@exemplo.com', phone_number: '+5511988880000')
    conversation

    expect do
      expect(call_tool(campo: 'email', valor: 'ANA@exemplo.com'))
        .to eq('Este e-mail já está cadastrado em outro contato: nada foi gravado. Siga o atendimento normalmente.')
    end.not_to change(Contact, :count)

    expect(contact.reload).to have_attributes(email: nil, name: 'Ana Perfil')
    expect(other.reload).to have_attributes(email: 'ana@exemplo.com', name: 'Beatriz Outra')
    expect(conversation.reload.contact_id).to eq(contact.id)
    expect(last_step.output).to eq('status' => 'email_taken', 'field' => 'email')
  end

  it 'saves an e-mail used by a contact of another account' do
    create(:contact, email: 'ana@exemplo.com')

    call_tool(campo: 'email', valor: 'ana@exemplo.com')

    expect(contact.reload.email).to eq('ana@exemplo.com')
  end

  it 'tells the e-mail of another contact when the database refuses it (a concurrent save)' do
    allow(contact).to receive(:update).and_raise(ActiveRecord::RecordNotUnique)
    allow(conversation).to receive(:contact).and_return(contact)

    expect(call_tool(campo: 'email', valor: 'ana@exemplo.com')).to start_with('Este e-mail já está cadastrado em outro contato')
    expect(last_step.output).to eq('status' => 'email_taken', 'field' => 'email')
  end

  it 'reports the e-mail the contact already has as unchanged' do
    contact.update!(email: 'ana@exemplo.com')

    expect(call_tool(campo: 'email', valor: 'ana@exemplo.com')).to eq('E-mail já era esse.')
    expect(last_step.output).to eq('status' => 'unchanged', 'field' => 'email')
  end

  it 'writes nothing for a value out of the format of the field' do
    ['ana', 'ana@', 'ana exemplo@x.com', '', 7].each do |value|
      expect(call_tool(campo: 'email', valor: value))
        .to eq('Valor inválido para email: nada foi gravado. Formato esperado: um endereço de e-mail (ex.: nome@exemplo.com).')
    end
    ['  ', 'a' * 101].each do |value|
      expect(call_tool(campo: 'nome', valor: value))
        .to eq('Valor inválido para nome: nada foi gravado. Formato esperado: um nome de até 100 caracteres.')
    end

    expect(contact.reload).to have_attributes(email: nil, name: 'Ana Perfil')
    expect(run.steps.map { |step| step.output['status'] }).to all(eq('invalid_value'))
  end

  # seen in production (playground #12, run #60): the customer did not know the e-mail, and the
  # model wrote one it made up
  it 'writes nothing the customer did not write, without counting it as an invalid value' do
    expect(call_tool(campo: 'email', valor: 'não soube informar'))
      .to eq('Valor inválido para email: nada foi gravado. Formato esperado: um endereço de e-mail (ex.: nome@exemplo.com).')
    expect(call_tool(campo: 'email', valor: 'nao_informado@exemplo.com'))
      .to eq('O cliente não escreveu esse valor de email na conversa: nada foi gravado. Não invente; grave só o que o cliente ' \
             'escreveu e, se ainda não tem o dado, pergunte ao cliente.')
    call_tool(campo: 'nome', valor: 'Ana Pereira')

    expect(contact.reload).to have_attributes(email: nil, name: 'Ana Perfil')
    expect(run.steps.order(:id).map(&:output)).to eq(
      [{ 'status' => 'invalid_value', 'field' => 'email' }, { 'status' => 'not_in_conversation', 'field' => 'email' },
       { 'status' => 'not_in_conversation', 'field' => 'name' }]
    )
  end

  it 'takes a name with the words the customer wrote or the ones of the profile name' do
    expect(call_tool(campo: 'nome', valor: 'Ana Perfil Souza')).to eq('Nome atualizado.')

    expect(contact.reload.name).to eq('Ana Perfil Souza')
  end

  it 'writes nothing when the Contact validations refuse the value, telling the model' do
    contact.update_column(:phone_number, '123') # rubocop:disable Rails/SkipsModelValidations

    expect(call_tool(campo: 'nome', valor: 'Ana Souza')).to eq('O cadastro recusou o valor de nome: nada foi gravado.')

    expect(contact.reload.name).to eq('Ana Perfil')
    expect(last_step.output).to eq('status' => 'rejected', 'field' => 'name', 'errors' => ['phone_number'])
  end

  context 'with only the e-mail allowed' do
    let(:fields) { %w[email] }

    it 'writes nothing for another field, the phone number included, telling the model the valid ones' do
      %w[nome name telefone phone_number].each do |field|
        expect(call_tool(campo: field, valor: 'x')).to eq('Campo inválido: nada foi gravado. Use um destes, escrito exatamente assim: email.')
      end

      expect(contact.reload).to have_attributes(name: 'Ana Perfil', phone_number: '+5511999990000')
      expect(run.steps.map(&:output)).to all(eq('status' => 'invalid'))
    end
  end

  context 'when simulated (the playground)' do
    let(:session) { create(:automato_agents_playground_session, team: team) }
    let(:run) do
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
    end
    let(:tool) { described_class.new(run: run, conversation: nil, simulated: true, config: config, customer_text: customer_text) }

    it 'checks the field and the value and records the call as simulated, saving nothing' do
      expect(call_tool(campo: 'email', valor: 'ana@exemplo.com')).to eq('E-mail atualizado.')
      call_tool(campo: 'email', valor: 'ana')

      expect(run.steps.map(&:output)).to eq(
        [
          { 'status' => 'updated', 'field' => 'email', 'value' => 'ana@exemplo.com', 'simulated' => true },
          { 'status' => 'invalid_value', 'field' => 'email', 'simulated' => true }
        ]
      )
      expect(contact.reload.email).to be_nil
    end
  end
end
