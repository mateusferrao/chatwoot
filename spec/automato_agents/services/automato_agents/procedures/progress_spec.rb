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

  it 'leaves a field the customer does not know not informed at once' do
    expect(progress.record('email', 'nao_informado').status).to eq('not_informed')
    expect(progress.attempts(procedure.field('email'))).to eq(0)
  end

  it 'tells an unknown field apart' do
    expect(progress.record('cpf', '123').status).to eq('unknown_field')
    expect(session.reload.procedure_state).to eq({})
  end

  it 'completes once every required field is valid or not informed, without waiting for the optional ones' do
    current = progress
    current.record('email', 'ana@exemplo.com')
    expect(current).not_to be_completed
    current.record('motivo', 'Acesso')

    expect(current).to have_attributes(completed?: true, completed_in_turn?: true)
    expect(current.pending_fields.map(&:key)).to eq(['produto'])
    expect(session.reload.procedure_state).to include('status' => 'completed', 'completed_at' => be_present)
  end

  it 'records nothing more once completed, and is no longer open' do
    current = progress
    current.record('email', 'ana@exemplo.com')
    current.record('motivo', 'Acesso')

    expect(progress).not_to be_completed_in_turn
    expect(progress.record('produto', 'Curso').status).to eq('procedure_completed')
    expect(described_class.open_for(version, session.reload)).to be_nil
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
