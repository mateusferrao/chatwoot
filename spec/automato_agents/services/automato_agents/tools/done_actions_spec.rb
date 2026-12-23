require 'rails_helper'

RSpec.describe AutomatoAgents::Tools::DoneActions do
  let(:team) { create(:automato_agents_team) }
  let(:conversation) { create(:conversation, account: team.account) }

  def conversation_run(target = conversation, status: 'succeeded')
    AutomatoAgents::Run.create!(account: team.account, team: team, conversation: target, status: status, started_at: Time.current)
  end

  def tool_call(run, name, output)
    run.add_step!(kind: 'tool_call', name: name, input: {}, output: output)
  end

  it 'lists the actions applied by the earlier runs of the conversation, oldest first, without repeats' do
    earlier = conversation_run
    tool_call(earlier, 'escrever_nota_interna', { status: 'written', chars: 30 })
    tool_call(earlier, 'aplicar_etiqueta', { status: 'invalid' })
    tool_call(earlier, 'atualizar_contato', { status: 'email_taken', field: 'email' })
    tool_call(earlier, 'definir_prioridade', { status: 'not_served' })
    tool_call(earlier, 'definir_prioridade', { error: 'ActiveRecord::ActiveRecordError', message: 'failed' })
    tool_call(earlier, 'default_api:aplicar_etiqueta', { status: 'applied', label: 'acesso' })
    earlier.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite', output: { status: 'applied' })
    later = conversation_run
    tool_call(later, 'definir_prioridade', { status: 'set', priority: 'urgent' })
    tool_call(later, 'aplicar_etiqueta', { status: 'already_present', label: 'acesso' })
    tool_call(later, 'definir_atributo', { status: 'saved', attribute: 'email_compra', owner: 'contact', value: 'ana@exemplo.com' })
    tool_call(later, 'atualizar_contato', { status: 'updated', field: 'email', value: 'ana@exemplo.com' })
    tool_call(later, 'escrever_nota_interna', { status: 'written', chars: 12 })
    tool_call(conversation_run(create(:conversation, account: team.account)), 'definir_prioridade', { status: 'set', priority: 'low' })
    current = conversation_run
    tool_call(current, 'definir_prioridade', { status: 'set', priority: 'high' })

    expect(described_class.new(current).summaries).to eq(
      ['nota interna escrita', 'prioridade urgent', 'etiqueta acesso', 'atributo email_compra do contato', 'e-mail do contato atualizado']
    )
  end

  it 'lists the actions applied by earlier runs that failed afterwards, as they were applied all the same' do
    tool_call(conversation_run(status: 'failed'), 'aplicar_etiqueta', { status: 'applied', label: 'acesso' })
    tool_call(conversation_run(status: 'running'), 'definir_prioridade', { status: 'set', priority: 'urgent' })

    expect(described_class.new(conversation_run).summaries).to eq(['etiqueta acesso', 'prioridade urgent'])
  end

  it 'reads only the latest calls' do
    earlier = conversation_run
    tool_call(earlier, 'definir_prioridade', { status: 'set', priority: 'low' })
    described_class::LIMIT.times { |index| tool_call(earlier, 'aplicar_etiqueta', { status: 'applied', label: "etiqueta#{index}" }) }

    actions = described_class.new(conversation_run).summaries

    expect(actions.size).to eq(described_class::LIMIT)
    expect(actions).not_to include('prioridade low')
  end

  it 'lists nothing for the first run of a conversation' do
    expect(described_class.new(conversation_run).summaries).to eq([])
  end

  it 'lists, in the playground, the simulated calls of the earlier runs of the same session only' do
    session = create(:automato_agents_playground_session, team: team)
    session_run = lambda do |target|
      AutomatoAgents::Run.create!(account: team.account, team: team, playground_session: target, status: 'succeeded', started_at: Time.current)
    end
    tool_call(session_run.call(session), 'escrever_nota_interna', { status: 'written', chars: 10, simulated: true })
    tool_call(session_run.call(create(:automato_agents_playground_session, team: team)), 'definir_prioridade',
              { status: 'set', priority: 'urgent', simulated: true })
    tool_call(conversation_run, 'aplicar_etiqueta', { status: 'applied', label: 'acesso' })

    expect(described_class.new(session_run.call(session)).summaries).to eq(['nota interna escrita'])
  end
end
