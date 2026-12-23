require 'rails_helper'

RSpec.describe AutomatoAgents::Procedures::NoteTemplate do
  let(:procedure_data) do
    {
      'key' => 'filtro', 'name' => 'Filtro', 'start' => 'Sempre',
      'fields' => [
        { 'key' => 'email', 'label' => 'E-mail', 'question' => 'E-mail?', 'type' => 'email', 'max_attempts' => 1 },
        { 'key' => 'motivo', 'label' => 'Motivo', 'question' => 'Motivo?', 'type' => 'choice',
          'options' => [{ 'value' => 'cancelamento', 'label' => 'Cancelamento ou reembolso' }] },
        { 'key' => 'produto', 'label' => 'Produto', 'question' => 'Produto?', 'type' => 'text', 'required' => false }
      ],
      'on_complete' => {
        'note_template' => "Nome: {{nome}}\nE-mail: {{ email }}\nMotivo: {{motivo.label}} ({{motivo}})\nProduto: {{produto}}\n" \
                           'Primeiro contato em: {{primeiro_contato}}',
        'handoff' => { 'message' => 'Passei.', 'destination' => { 'type' => 'none' } }
      }.merge(on_complete)
    }
  end
  let(:on_complete) { {} }
  let(:version) { create(:automato_agents_agent_version, procedures: [procedure_data]) }
  let(:session) { create(:automato_agents_playground_session, team: version.team, agent_version: version) }
  let(:progress) { AutomatoAgents::Procedures::Progress.new(AutomatoAgents::Procedure.of(version), session) }
  # 22:05 in São Paulo (UTC-3) is already the next day in UTC
  let(:first_contact_at) { Time.utc(2026, 12, 24, 1, 5) }

  def render(contact_name: 'Ana Souza')
    described_class.new(progress, contact_name: contact_name, first_contact_at: first_contact_at).render
  end

  it 'fills every variable: the values, the label of the option, the contact name and the first contact in São Paulo time' do
    progress.record('email', 'ana@exemplo.com')
    progress.record('produto', 'Curso de inglês')
    progress.record('motivo', 'cancelamento')

    expect(render).to eq(
      "Nome: Ana Souza\nE-mail: ana@exemplo.com\nMotivo: Cancelamento ou reembolso (cancelamento)\nProduto: Curso de inglês\n" \
      'Primeiro contato em: 23/12/2026 22:05'
    )
  end

  it 'writes the default text for a field not informed, an optional field not given and a contact without a name' do
    progress.record('email', 'ana')
    progress.record('motivo', 'cancelamento')

    expect(render(contact_name: nil)).to eq(
      "Nome: não soube informar\nE-mail: não soube informar\nMotivo: Cancelamento ou reembolso (cancelamento)\n" \
      "Produto: não soube informar\nPrimeiro contato em: 23/12/2026 22:05"
    )
  end

  context 'with a text of its own for what was not informed' do
    let(:on_complete) { { 'not_informed_text' => 'não informado' } }

    it 'uses it' do
      progress.record('email', 'nao_informado')

      expect(render).to include('E-mail: não informado', 'Motivo: não informado (não informado)')
    end
  end

  it 'lists the variables of a template' do
    expect(described_class.variables('{{a}} {{ b.label }} {{nome}} {x}')).to eq([['a', false], ['b', true], ['nome', false]])
  end
end
