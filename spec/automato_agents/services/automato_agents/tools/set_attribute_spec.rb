require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::SetAttribute do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:contact) { create(:contact, account: account, custom_attributes: { 'cidade' => 'Recife' }) }
  let(:conversation) { create(:conversation, account: account, contact: contact, custom_attributes: { 'origem' => 'anuncio' }) }
  let(:run) { AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'running', started_at: Time.current) }
  let(:conversation_attributes) { %w[motivo quantidade cliente_antigo data_compra pagina] }
  let(:contact_attributes) { %w[email_compra] }
  let(:config) do
    AutomatoAgents::AgentTools.new(
      'set_attribute' => { 'enabled' => true, 'conversation_attributes' => conversation_attributes, 'contact_attributes' => contact_attributes }
    )
  end
  let(:tool) { described_class.new(run: run, conversation: conversation, simulated: false, config: config) }

  before do
    # the team answers the conversation (Run#still_served?, checked before each action)
    allow(run).to receive(:still_served?).and_return(true)
    define_attribute('motivo', 'Motivo do contato', :list, :conversation_attribute, attribute_values: %w[Cancelamento Reembolso])
    define_attribute('quantidade', 'Quantidade', :number, :conversation_attribute)
    define_attribute('cliente_antigo', 'Já é cliente', :checkbox, :conversation_attribute)
    define_attribute('data_compra', 'Data da compra', :date, :conversation_attribute)
    define_attribute('pagina', 'Página', :link, :conversation_attribute)
    define_attribute('email_compra', 'E-mail da compra', :text, :contact_attribute)
  end

  def define_attribute(key, name, type, model, **attributes)
    create(:custom_attribute_definition, account: account, attribute_key: key, attribute_display_name: name,
                                         attribute_display_type: type, attribute_model: model, **attributes)
  end

  def call_tool(arguments)
    tool.execute(nil, **arguments)
  end

  def last_step
    run.steps.where(kind: 'tool_call').order(:id).last
  end

  it 'is offered to the model by its pt-BR name, with the allowed keys and the format of each in the parameter descriptions' do
    expect(tool.name).to eq('definir_atributo')
    expect(tool).to be_available
    properties = tool.parameters_schema['properties']
    expect(properties['atributo']['description'])
      .to eq('Um destes atributos, escrito exatamente assim: motivo, quantidade, cliente_antigo, data_compra, pagina, email_compra.')
    expect(properties['valor']['description']).to eq(<<~TEXT.chomp)
      O valor, no formato do atributo:
      - motivo (Motivo do contato, da conversa): um destes valores, escrito exatamente assim: Cancelamento, Reembolso
      - quantidade (Quantidade, da conversa): número, com ponto antes dos decimais (ex.: 42 ou 3.5)
      - cliente_antigo (Já é cliente, da conversa): true ou false
      - data_compra (Data da compra, da conversa): data no formato AAAA-MM-DD (ex.: 2026-12-22)
      - pagina (Página, da conversa): endereço que começa com http:// ou https://, de até 2000 caracteres
      - email_compra (E-mail da compra, do contato): texto de até 500 caracteres
    TEXT
    expect(tool.parameters_schema['required']).to eq(%w[atributo valor])
  end

  it 'gives the model the description of an attribute the account wrote, as data' do
    CustomAttributeDefinition.find_by!(attribute_key: 'email_compra').update!(attribute_description: "O e-mail usado\nna compra")

    expect(tool.parameters_schema.dig('properties', 'valor', 'description'))
      .to include('- email_compra (E-mail da compra, do contato; descrição: O e-mail usado na compra): texto de até 500 caracteres')
  end

  it 'writes a conversation attribute merged into the ones it has, and records the call' do
    expect(call_tool(atributo: 'motivo', valor: 'reembolso')).to eq('Atributo "motivo" gravado.')

    expect(conversation.reload.custom_attributes).to eq('origem' => 'anuncio', 'motivo' => 'Reembolso')
    expect(contact.reload.custom_attributes).to eq('cidade' => 'Recife')
    expect(last_step).to have_attributes(
      name: 'definir_atributo', input: { 'atributo' => 'motivo', 'valor' => 'reembolso' },
      output: { 'status' => 'saved', 'attribute' => 'motivo', 'owner' => 'conversation', 'value' => 'Reembolso' }, duration_ms: be >= 0
    )
  end

  it 'writes a contact attribute on the contact of the conversation, merged into the ones it has' do
    call_tool(atributo: 'email_compra', valor: ' ana@exemplo.com ')

    expect(contact.reload.custom_attributes).to eq('cidade' => 'Recife', 'email_compra' => 'ana@exemplo.com')
    expect(conversation.reload.custom_attributes).to eq('origem' => 'anuncio')
    expect(last_step.output).to eq('status' => 'saved', 'attribute' => 'email_compra', 'owner' => 'contact', 'value' => 'ana@exemplo.com')
  end

  it 'reports a value the record already has as unchanged, writing nothing' do
    conversation.update!(custom_attributes: { 'origem' => 'anuncio', 'motivo' => 'Reembolso' })

    expect(call_tool(atributo: 'motivo', valor: 'reembolso')).to eq('O atributo "motivo" já tinha esse valor.')
    expect(last_step.output).to eq('status' => 'unchanged', 'attribute' => 'motivo', 'owner' => 'conversation', 'value' => 'Reembolso')
    expect(call_tool(atributo: 'motivo', valor: 'Cancelamento')).to eq('Atributo "motivo" gravado.')
  end

  it 'keeps a key written by someone else since the conversation was loaded' do
    Conversation.find(conversation.id).update!(custom_attributes: { 'origem' => 'anuncio', 'canal' => 'site' })

    call_tool(atributo: 'quantidade', valor: '2')

    expect(conversation.reload.custom_attributes).to eq('origem' => 'anuncio', 'canal' => 'site', 'quantidade' => 2)
  end

  describe 'values by the type of the attribute' do
    {
      'text' => ['email_compra', ['ana@exemplo.com', 'ana@exemplo.com']],
      'number (integer)' => ['quantidade', ['3', 3]],
      'number (decimal)' => ['quantidade', ['-2.5', -2.5]],
      'list (any case)' => ['motivo', %w[CANCELAMENTO Cancelamento]],
      'checkbox' => ['cliente_antigo', ['true', true]],
      'checkbox (false)' => ['cliente_antigo', ['False', false]],
      'date' => ['data_compra', ['2026-12-20', '2026-12-20T12:00:00.000Z']],
      'link' => ['pagina', ['https://exemplo.com/pedido?id=1', 'https://exemplo.com/pedido?id=1']]
    }.each do |type, (key, (given, stored))|
      it "stores a valid #{type} value as the Chatwoot dashboard does" do
        expect(call_tool(atributo: key, valor: given)).to eq("Atributo \"#{key}\" gravado.")

        record = key == 'email_compra' ? contact : conversation
        expect(record.reload.custom_attributes[key]).to eq(stored)
      end
    end

    it 'takes JSON numbers and booleans as the model may send them' do
      call_tool(atributo: 'quantidade', valor: 7)
      call_tool(atributo: 'cliente_antigo', valor: false)

      expect(conversation.reload.custom_attributes).to include('quantidade' => 7, 'cliente_antigo' => false)
    end

    {
      'text' => ['email_compra', ['', '   ', 'a' * 501, ['lista'], nil], 'texto de até 500 caracteres'],
      'number' => ['quantidade', ['dois', '1,5', '1.', '12abc', true], 'número, com ponto antes dos decimais (ex.: 42 ou 3.5)'],
      'list' => ['motivo', ['Troca', ''], 'um destes valores, escrito exatamente assim: Cancelamento, Reembolso'],
      'checkbox' => ['cliente_antigo', %w[sim 1 yes], 'true ou false'],
      'date' => ['data_compra', ['20/12/2026', '2026-02-30', '2026-12-20T10:00:00Z', 'ontem'], 'data no formato AAAA-MM-DD (ex.: 2026-12-22)'],
      'link' => ['pagina', ['exemplo.com', 'ftp://exemplo.com/a', 'javascript:alert(1)', 'https://', "https://#{'a' * 2000}.com"],
                 'endereço que começa com http:// ou https://, de até 2000 caracteres']
    }.each do |type, (key, invalid_values, hint)|
      it "writes nothing for an invalid #{type} value and tells the model the expected format" do
        invalid_values.each do |value|
          expect(call_tool(atributo: key, valor: value))
            .to eq("Valor inválido para \"#{key}\": nada foi gravado. Formato esperado: #{hint}."), "expected #{value.inspect} to be invalid"
        end

        expect(conversation.reload.custom_attributes).to eq('origem' => 'anuncio')
        expect(contact.reload.custom_attributes).to eq('cidade' => 'Recife')
        expect(run.steps.map(&:output)).to all(eq('status' => 'invalid_value', 'attribute' => key))
      end
    end
  end

  it 'stores a date the dashboard shows on the same day in Brazil, and the filters read as that day' do
    call_tool(atributo: 'data_compra', valor: '2026-12-22')

    stored = conversation.reload.custom_attributes['data_compra']
    expect(Time.zone.parse(stored).in_time_zone('America/Sao_Paulo').to_date).to eq(Date.new(2026, 12, 22))
    expect(Time.zone.parse(stored).in_time_zone('Asia/Tokyo').to_date).to eq(Date.new(2026, 12, 22))
    # the filters read (custom_attributes ->> key)::date
    stored_value = Arel::Nodes::InfixOperation.new('->>', Conversation.arel_table[:custom_attributes], Arel::Nodes.build_quoted('data_compra'))
    expect(Conversation.where(id: conversation.id).pick(Arel::Nodes::NamedFunction.new('CAST', [stored_value.as('date')])))
      .to eq(Date.new(2026, 12, 22))
  end

  describe 'the regex_pattern of a text attribute' do
    before do
      CustomAttributeDefinition.find_by!(attribute_key: 'email_compra').update!(regex_pattern: '/^[^@\\s]+@[^@\\s]+$/i', regex_cue: 'um e-mail')
    end

    it 'saves only a value that matches it, telling the model its cue' do
      hint = 'texto de até 500 caracteres, em uma linha, no formato: um e-mail'

      expect(tool.parameters_schema.dig('properties', 'valor', 'description')).to include("email_compra (E-mail da compra, do contato): #{hint}")
      expect(call_tool(atributo: 'email_compra', valor: 'ana sem arroba')).to eq(
        "Valor inválido para \"email_compra\": nada foi gravado. Formato esperado: #{hint}."
      )
      expect(call_tool(atributo: 'email_compra', valor: "x\nana@exemplo.com")).to start_with('Valor inválido')
      expect(call_tool(atributo: 'email_compra', valor: 'ANA@exemplo.com')).to eq('Atributo "email_compra" gravado.')

      expect(contact.reload.custom_attributes['email_compra']).to eq('ANA@exemplo.com')
    end

    it 'refuses a value whose check runs past the regex timeout' do
      # a backreference keeps Ruby from making this catastrophic pattern linear
      CustomAttributeDefinition.find_by!(attribute_key: 'email_compra').update!(regex_pattern: '/^(a+)+\\1$/')

      started_at = Time.current
      expect(call_tool(atributo: 'email_compra', valor: "#{'a' * 40}!")).to start_with('Valor inválido')
      expect(Time.current - started_at).to be < 2
    end

    it 'shows the pattern itself without a cue' do
      CustomAttributeDefinition.find_by!(attribute_key: 'email_compra').update!(regex_pattern: '/^\\d{11}$/', regex_cue: nil)

      expect(tool.parameters_schema.dig('properties', 'valor', 'description'))
        .to include('texto de até 500 caracteres, em uma linha, no formato: a expressão regular /^\\d{11}$/')
    end

    it 'is left out when it does not compile or is not stored between slashes' do
      # a different value each time: the same call again in the run would not be applied twice
      ['/[a-/', '^\\d+$'].each_with_index do |pattern, index|
        CustomAttributeDefinition.find_by!(attribute_key: 'email_compra').update!(regex_pattern: pattern)
        fresh_tool = described_class.new(run: run, conversation: conversation, simulated: false, config: config)

        expect(fresh_tool.execute(nil, atributo: 'email_compra', valor: "qualquer texto #{index}")).to eq('Atributo "email_compra" gravado.')
      end
    end
  end

  it 'shows the list values to the model cleaned like the other texts of the account, matching them either way' do
    CustomAttributeDefinition.find_by!(attribute_key: 'motivo').update!(attribute_values: ["Troca\n<de produto>", 'Reembolso'])

    expect(tool.parameters_schema.dig('properties', 'valor', 'description'))
      .to include('um destes valores, escrito exatamente assim: Troca ‹de produto›, Reembolso')
    expect(call_tool(atributo: 'motivo', valor: 'troca ‹de produto›')).to eq('Atributo "motivo" gravado.')

    expect(conversation.reload.custom_attributes['motivo']).to eq("Troca\n<de produto>")
  end

  it 'writes nothing for a key out of the list, telling the model the valid ones' do
    define_attribute('outro', 'Outro', :text, :conversation_attribute)
    valid_keys = 'motivo, quantidade, cliente_antigo, data_compra, pagina, email_compra'

    [{ atributo: 'outro', valor: 'x' }, { atributo: 'cidade', valor: 'x' }, { valor: 'x' }].each do |arguments|
      expect(call_tool(arguments)).to eq("Atributo inválido: nada foi gravado. Use um destes, escrito exatamente assim: #{valid_keys}.")
    end

    expect(conversation.reload.custom_attributes).to eq('origem' => 'anuncio')
    expect(run.steps.map(&:output)).to all(eq('status' => 'invalid'))
  end

  it 'reads each key with the model of its list: a contact definition with a conversation key is not written' do
    define_attribute('motivo', 'Motivo (contato)', :text, :contact_attribute)

    call_tool(atributo: 'motivo', valor: 'Reembolso')

    expect(conversation.reload.custom_attributes).to include('motivo' => 'Reembolso')
    expect(contact.reload.custom_attributes).to eq('cidade' => 'Recife')
  end

  it 'writes nothing when the record refuses it, telling the model' do
    allow(conversation).to receive(:update).and_return(false)

    expect(call_tool(atributo: 'quantidade', valor: '1')).to eq('Não foi possível gravar "quantidade": nada foi gravado.')

    expect(last_step.output).to eq('status' => 'rejected', 'attribute' => 'quantidade', 'owner' => 'conversation')
  end

  context 'when simulated (the playground)' do
    let(:session) { create(:automato_agents_playground_session, team: team) }
    let(:run) do
      AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
    end
    let(:tool) { described_class.new(run: run, conversation: nil, simulated: true, config: config) }

    it 'checks the key and the value and records the call as simulated, writing nothing' do
      expect(call_tool(atributo: 'email_compra', valor: 'ana@exemplo.com')).to eq('Atributo "email_compra" gravado.')
      call_tool(atributo: 'quantidade', valor: 'dois')

      expect(run.steps.map(&:output)).to eq(
        [
          { 'status' => 'saved', 'attribute' => 'email_compra', 'owner' => 'contact', 'value' => 'ana@exemplo.com', 'simulated' => true },
          { 'status' => 'invalid_value', 'attribute' => 'quantidade', 'simulated' => true }
        ]
      )
      expect(contact.reload.custom_attributes).to eq('cidade' => 'Recife')
    end

    it 'takes the last value simulated for the key in the session as the one of the record, turn after turn' do
      statuses = %w[2 2 3 2].map do |value|
        turn = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'running', started_at: Time.current)
        described_class.new(run: turn, conversation: nil, simulated: true, config: config).execute(nil, atributo: 'quantidade', valor: value)
        turn.steps.sole.output['status']
      end

      expect(statuses).to eq(%w[saved unchanged saved saved])
    end
  end

  describe 'definitions no longer in the account' do
    it 'leaves out a key whose definition was deleted since the version was saved' do
      CustomAttributeDefinition.find_by!(account: account, attribute_key: 'pagina').destroy!

      expect(tool.parameters_schema.dig('properties', 'atributo', 'description')).not_to include('pagina')
      expect(call_tool(atributo: 'pagina', valor: 'https://exemplo.com')).to start_with('Atributo inválido')
      expect(tool).to be_available
    end

    it 'is not available once no definition of the version is left in the account' do
      account.custom_attribute_definitions.destroy_all

      expect(tool).not_to be_available
    end
  end
end
