require 'rails_helper'

RSpec.describe AutomatoAgents::Procedures::Progress do
  let(:procedure_data) do
    {
      'key' => 'filtro', 'name' => 'Filtro', 'start' => 'Sempre',
      'fields' => [
        { 'key' => 'email', 'label' => 'E-mail', 'question' => 'Qual é o seu e-mail?', 'type' => 'email', 'max_attempts' => 2 },
        { 'key' => 'motivo', 'label' => 'Motivo', 'question' => 'Qual é o motivo?', 'type' => 'choice',
          'options' => [{ 'value' => 'acesso', 'label' => 'Acesso' }] },
        { 'key' => 'produto', 'label' => 'Produto', 'question' => 'Qual produto?', 'type' => 'text', 'required' => false }
      ],
      'on_complete' => { 'handoff' => { 'message' => 'Passei.', 'destination' => { 'type' => 'none' } } }
    }
  end
  let(:version) { create(:automato_agents_agent_version, procedures: [procedure_data]) }
  let(:session) { create(:automato_agents_playground_session, team: version.team, agent_version: version) }
  let(:procedure) { AutomatoAgents::Procedure.of(version) }

  def progress
    described_class.new(procedure, session.reload)
  end

  it 'keeps a valid value in the store and starts the procedure' do
    current = progress
    outcome = current.record('email', 'Ana@Exemplo.com')

    expect(outcome).to have_attributes(status: 'valid', field: procedure.field('email'))
    expect(current).to be_started
    expect(progress.value(procedure.field('email'))).to eq('ana@exemplo.com')
    expect(session.reload.procedure_state).to include(
      'key' => 'filtro', 'status' => 'active',
      'fields' => { 'email' => { 'status' => 'valid', 'value' => 'ana@exemplo.com' } }
    )
  end

  it 'counts the invalid attempts and leaves the field not informed at max_attempts' do
    first = progress.record('email', 'ana')
    expect(first).to have_attributes(status: 'retry', attempts: 1, reason: 'não é um endereço de e-mail válido')

    second = progress.record('email', 'ana@')
    expect(second).to have_attributes(status: 'not_informed', attempts: 2)
    current = progress
    expect(current.not_informed_fields.map(&:key)).to eq(['email'])
    expect(current.next_field.key).to eq('motivo')
    expect(current.record('email', 'ana@exemplo.com').status).to eq('already_recorded')
  end

  it 'counts one attempt per field in a turn, whatever the refusals after the first' do
    progress.next_field_asked!
    current = progress
    first = current.record('email', 'ana@gmail')

    expect(first).to have_attributes(status: 'retry', attempts: 1, repeated: nil)
    expect(current.record('email', ' ana@gmail ')).to have_attributes(status: 'retry', attempts: 1, reason: first.reason, repeated: true)
    expect(current.record('email', 'ana@hotmail')).to have_attributes(status: 'retry', attempts: 1, repeated: true)
    expect(current.record('email', '')).to have_attributes(status: 'retry', attempts: 1, repeated: true)
    expect(current.record('email', 'nao_informado')).to have_attributes(status: 'declined', attempts: 1, repeated: true)
    expect(progress.attempts(procedure.field('email'))).to eq(1)
    expect(current.record('email', 'ana@gmail.com').status).to eq('valid')
  end

  it 'counts one attempt for each field refused in the turn' do
    current = progress
    current.record('email', 'ana')

    expect(current.record('motivo', 'outro')).to have_attributes(status: 'retry', attempts: 1, repeated: nil)
  end

  it 'reads the spellings of nao_informado as it, never as the value of a field' do
    session.update!(procedure_state: { 'key' => 'filtro', 'fields' => { 'produto' => { 'asked' => true } } })

    ['Não informado', 'NÃO_INFORMADO', ' nao informado '].each do |raw|
      expect(described_class.not_informed_value?(raw)).to be(true)
    end
    expect(described_class.not_informed_value?('não informou')).to be(false)
    expect(progress.record('produto', 'não_informado')).to have_attributes(status: 'declined', attempts: 1)
    expect(progress.value(procedure.field('produto'))).to be_nil
  end

  it 'counts the same invalid value again in another turn' do
    progress.record('email', 'ana@gmail')

    expect(progress.record('email', 'ana@gmail')).to have_attributes(status: 'not_informed', attempts: 2)
  end

  it 'counts an attempt for a field the customer was asked and did not give, and leaves it not informed at max_attempts' do
    progress.next_field_asked!
    current = progress

    expect(current.record('email', 'nao_informado')).to have_attributes(status: 'declined', attempts: 1)
    expect(current.record('email', 'Não informado')).to have_attributes(status: 'declined', attempts: 1, repeated: true)
    expect(session.reload.procedure_state['fields']['email']).to eq('attempts' => 1, 'asked' => true)
    expect(current).not_to be_completing

    # in the next turn
    expect(progress.record('email', 'nao_informado')).to have_attributes(status: 'not_informed', attempts: 2)
    expect(session.reload.procedure_state['fields']['email']).to eq('status' => 'not_informed', 'attempts' => 2, 'asked' => true)
  end

  it 'records nothing as not informed for a field the customer was not asked yet' do
    current = progress
    outcome = current.record('email', 'NAO_INFORMADO')

    expect(outcome).to have_attributes(status: 'not_asked', field: procedure.field('email'))
    expect(current).not_to be_started
    expect(session.reload.procedure_state).to eq({})
  end

  it 'marks the next field as asked, once, without starting the procedure' do
    progress.next_field_asked!
    progress.next_field_asked!

    expect(session.reload.procedure_state).to eq('key' => 'filtro', 'fields' => { 'email' => { 'asked' => true } })
    expect(progress).not_to be_started
    expect(progress.asked?(procedure.field('motivo'))).to be(false)
  end

  it 'keeps a text over the limit of its field cut there, without an attempt' do
    current = progress
    outcome = current.record('produto', 'a' * 600)

    expect(outcome).to have_attributes(status: 'valid', truncated: true)
    expect(current.value(procedure.field('produto'))).to eq("#{'a' * 499}…")
  end

  it 'tells an unknown field apart' do
    expect(progress.record('cpf', '123').status).to eq('unknown_field')
    expect(session.reload.procedure_state).to eq({})
  end

  it 'is completing once every required field is done, still recording the optional ones, and completed only by complete!' do
    current = progress
    current.record('email', 'ana@exemplo.com')
    expect(current).not_to be_completing
    current.record('motivo', 'Acesso')

    expect(current).to be_completing
    expect(current.record('produto', 'Curso X').status).to eq('valid')
    expect(session.reload.procedure_state).to include('status' => 'active')
    expect(described_class.open_for(version, session)).to be_completing

    current.complete!
    expect(session.reload.procedure_state).to include('status' => 'completed', 'completed_at' => be_present)
    expect(described_class.open_for(version, session)).to be_nil
  end

  it 'reads the progress of another procedure key as not started' do
    fields = { 'email' => { 'status' => 'valid', 'value' => 'x@y.com' } }
    session.update!(procedure_state: { 'key' => 'outro', 'status' => 'completed', 'fields' => fields })

    current = described_class.open_for(version, session)
    expect(current).not_to be_started
    expect(current.pending_fields.map(&:key)).to eq(%w[email motivo produto])
  end

  it 'has no progress for a version without a procedure' do
    expect(described_class.open_for(create(:automato_agents_agent_version), session)).to be_nil
    expect(described_class.open_for(nil, session)).to be_nil
  end
end
