require 'rails_helper'

RSpec.describe AutomatoAgents::ProceduresValidator do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:chatwoot_team) { create(:team, account: account) }
  # The reference configuration (README), with a destination of the account.
  let(:procedures) do
    data = JSON.parse(Rails.root.join('docs/fork/agentes/exemplos/filtro-inicial-bettina.json').read)
    data.first['on_complete']['handoff']['destination'] = { 'type' => 'team', 'id' => chatwoot_team.id }
    data
  end
  let(:procedure) { procedures.first }

  before do
    %w[acesso pagamento cancelamento conteudo compra].each { |title| create(:label, account: account, title: title) }
  end

  def errors_of(data = procedures)
    version = build(:automato_agents_agent_version, team: team, procedures: data)
    version.validate
    version.errors.full_messages
  end

  it 'accepts the reference configuration and an empty list' do
    expect(errors_of).to be_empty
    expect(errors_of([])).to be_empty
  end

  it 'refuses the reference configuration as it is, with the destination to replace' do
    expect(errors_of(JSON.parse(Rails.root.join('docs/fork/agentes/exemplos/filtro-inicial-bettina.json').read)))
      .to eq(['Form procedure needs to hand off to a confirmed agent of an inbox of the team, or an administrator of the account'])
  end

  it 'refuses text that is not JSON' do
    expect(errors_of('[{"key": ')).to eq(['Form procedure is not valid JSON: check the quotes, commas and brackets'])
  end

  it 'tells each problem of the shape with its path' do
    procedure['fields'][1]['type'] = 'select'
    procedure['fields'][0].delete('question')
    procedure['key'] = 'Filtro Inicial'
    procedure['extra'] = true

    expect(errors_of).to contain_exactly(
      'Form procedure at [0].key: invalid format (lowercase letters, digits and _, starting with a letter)',
      'Form procedure at [0].extra: key not allowed here',
      'Form procedure at [0].fields[0]: missing question',
      'Form procedure at [0].fields[1].type: must be one of: email, phone, cpf, text, choice'
    )
  end

  it 'refuses more than one procedure and a value that is not a list' do
    expect(errors_of(procedures + [procedure.merge('key' => 'outro')])).to eq(['Form procedure at (root): must have at most 1 item(s)'])
    expect(errors_of({ 'key' => 'x' })).to eq(['Form procedure at (root): must be of type array'])
  end

  it 'refuses labels, attributes and destinations that are not of the account' do
    procedure['on_complete']['labels_by_option']['motivo']['outro'] = 'nao-existe'
    procedure['on_complete']['attributes'] = { 'email' => 'email_compra' }
    procedure['on_complete']['handoff']['destination'] = { 'type' => 'team', 'id' => create(:team).id }

    expect(errors_of).to contain_exactly(
      'Form procedure names labels that are not of the account of the version: nao-existe',
      'Form procedure names custom attributes that are not of the account of the version: email_compra',
      'Form procedure needs to hand off to a team of the account of the version'
    )
  end

  it 'refuses an attribute key the account has for both the conversation and the contact' do
    %w[conversation_attribute contact_attribute].each do |model|
      create(:custom_attribute_definition, account: account, attribute_key: 'email_compra', attribute_model: model, attribute_display_type: 'text')
    end
    procedure['on_complete']['attributes'] = { 'email' => 'email_compra' }

    expect(errors_of).to eq(['Form procedure names custom attributes the account has for both the conversation and the contact: email_compra'])
  end

  it 'refuses options, fields and variables that do not exist' do
    procedure['on_complete']['priority_by_option'] = { 'motivo' => { 'reembolso' => 'high' }, 'email' => { 'x' => 'low' } }
    procedure['on_complete']['labels_by_option']['assunto'] = { 'x' => 'acesso' }
    procedure['on_complete']['contact_email_field'] = 'resumo'
    procedure['on_complete']['attributes'] = { 'telefone' => 'x' }
    procedure['on_complete']['note_template'] = 'Motivo: {{motivo.label}} {{email.label}} {{telefone}} {{nome}}'

    expect(errors_of).to include(
      'Form procedure names in priority_by_option options the field "motivo" does not have: reembolso',
      'Form procedure names in priority_by_option the field "email", which is not a choice field',
      'Form procedure names in labels_by_option a field that does not exist: "assunto"',
      'Form procedure needs contact_email_field to be an email field ("resumo" is not)',
      'Form procedure names in attributes a field that does not exist: "telefone"',
      'Form procedure uses note_template variables that do not exist: email.label, telefone'
    )
  end

  it 'refuses repeated and reserved fields, options out of choice fields, no required field and a blank handoff message' do
    procedure['fields'] = [
      { 'key' => 'nome', 'label' => 'Nome', 'question' => 'Nome?', 'type' => 'text', 'required' => false,
        'options' => [{ 'value' => 'a', 'label' => 'A' }] },
      { 'key' => 'nome', 'label' => 'Nome', 'question' => 'Nome?', 'type' => 'choice', 'required' => false,
        'options' => [{ 'value' => 'a', 'label' => 'A' }, { 'value' => 'a', 'label' => 'B' }] }
    ]
    procedure['on_complete'] = { 'handoff' => { 'message' => ' ', 'destination' => { 'type' => 'none' } } }

    expect(errors_of).to contain_exactly(
      'Form procedure has repeated fields: nome',
      'Form procedure uses reserved names as fields: nome (nome and primeiro_contato are note variables)',
      'Form procedure needs at least one required field',
      'Form procedure only takes options in choice fields (field "nome")',
      'Form procedure has repeated options in the field "nome": a',
      'Form procedure needs the handoff message (on_complete.handoff.message)'
    )
  end
end
