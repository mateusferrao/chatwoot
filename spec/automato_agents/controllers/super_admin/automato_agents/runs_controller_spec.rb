require 'rails_helper'

RSpec.describe 'Super Admin automato agents runs', type: :request do
  let(:account) { create(:account, name: 'Clínica Sorriso') }
  let(:team) { create(:automato_agents_team, account: account, name: 'Atendimento') }
  let(:conversation) { create(:conversation, account: account) }

  def create_run(**attributes)
    AutomatoAgents::Run.create!(account: account, team: team, conversation: conversation, status: 'succeeded', **attributes)
  end

  def listed_ids
    response.body.scan(%r{/super_admin/automato_agents/runs/(\d+)}).flatten.uniq.map(&:to_i)
  end

  context 'when it is not an authenticated super admin' do
    it 'redirects the list and the run page' do
      run = create_run

      get '/super_admin/automato_agents/runs'
      expect(response).to have_http_status(:redirect)

      sign_in(create(:user, account: account, role: :administrator), scope: :user)
      get "/super_admin/automato_agents/runs/#{run.id}"
      expect(response).to have_http_status(:redirect)
    end
  end

  context 'when it is an authenticated super admin' do
    before do
      sign_in(create(:super_admin), scope: :super_admin)
    end

    it 'lists the runs newest first, without new nor edit actions' do
      older = create_run
      newer = create_run(status: 'failed')

      get '/super_admin/automato_agents/runs'

      expect(response).to have_http_status(:success)
      expect(listed_ids).to eq([newer.id, older.id])
      expect(response.body).to include('Clínica Sorriso', 'Atendimento', "##{conversation.display_id}", 'Failed')
      expect(response.body).not_to include('/super_admin/automato_agents/runs/new', "/runs/#{older.id}/edit")
    end

    it 'labels the list with the translated count and column names' do
      create_run
      create_run

      get '/super_admin/automato_agents/runs'

      expect(response.body).to include('2 turns', 'Duration', 'Cost')
      expect(response.body).not_to include('automato agents/run', 'Duration Ms', 'Cost Usd')
    end

    it 'filters by account, team, conversation and status' do
      run = create_run(status: 'failed')
      create_run(status: 'succeeded')
      other_account_run = AutomatoAgents::Run.create!(
        account: create(:account), team: create(:automato_agents_team), conversation: create(:conversation), status: 'failed'
      )

      get '/super_admin/automato_agents/runs', params: { account_id: account.id, status: 'failed' }
      expect(listed_ids).to eq([run.id])

      get '/super_admin/automato_agents/runs', params: { team_id: other_account_run.team_id }
      expect(listed_ids).to eq([other_account_run.id])

      get '/super_admin/automato_agents/runs', params: { conversation_id: conversation.id, status: 'failed' }
      expect(listed_ids).to eq([run.id])
    end

    it 'shows a playground run with its session in place of the conversation, and filters by origin' do
      conversation_run = create_run
      session = create(:automato_agents_playground_session, team: team)
      playground_run = AutomatoAgents::Run.create!(account: account, team: team, playground_session: session, status: 'succeeded')

      get '/super_admin/automato_agents/runs'
      expect(listed_ids).to eq([playground_run.id, conversation_run.id])
      expect(response.body).to include("Playground ##{session.id}", "/super_admin/automato_agents/playground_sessions/#{session.id}")

      get "/super_admin/automato_agents/runs/#{playground_run.id}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include("Playground ##{session.id}")

      get '/super_admin/automato_agents/runs', params: { origin: 'playground' }
      expect(listed_ids).to eq([playground_run.id])

      get '/super_admin/automato_agents/runs', params: { origin: 'conversations' }
      expect(listed_ids).to eq([conversation_run.id])

      get '/super_admin/automato_agents/runs', params: { origin: 'whatsapp' }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'filters by period in days of the Sao Paulo time zone, both ends inclusive' do
      # 23:30 of Dec 19 in Sao Paulo
      late_evening = create_run(created_at: Time.utc(2026, 12, 20, 2, 30))
      next_day = create_run(created_at: Time.utc(2026, 12, 20, 15, 0))

      get '/super_admin/automato_agents/runs', params: { from: '2026-12-20' }
      expect(listed_ids).to eq([next_day.id])

      get '/super_admin/automato_agents/runs', params: { to: '2026-12-19' }
      expect(listed_ids).to eq([late_evening.id])

      get '/super_admin/automato_agents/runs', params: { from: '2026-12-19', to: '2026-12-20' }
      expect(listed_ids).to eq([next_day.id, late_evening.id])
    end

    it 'rejects an unknown status or a malformed day' do
      get '/super_admin/automato_agents/runs', params: { status: 'paused' }
      expect(response).to have_http_status(:unprocessable_entity)

      get '/super_admin/automato_agents/runs', params: { from: '20/12/2026' }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'rejects a filter that is not a single value' do
      get '/super_admin/automato_agents/runs?from[]=2026-12-20'
      expect(response).to have_http_status(:unprocessable_entity)

      get '/super_admin/automato_agents/runs?status[]=failed'
      expect(response).to have_http_status(:unprocessable_entity)

      get '/super_admin/automato_agents/runs?account_id[x]=1'
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'shows a run with its steps in order, what each one received and returned, and the error' do
      run = create_run(status: 'failed', started_at: Time.utc(2026, 12, 21, 12, 0, 0), finished_at: Time.utc(2026, 12, 21, 12, 0, 2),
                       cost_usd: 0.000321, error_class: 'RubyLLM::RateLimitError', error_message: 'Too many requests')
      run.add_step!(kind: 'knowledge_search', input: { query: 'Vocês abrem sábado?' }, output: { chunks: [{ score: 0.71 }] },
                    duration_ms: 120)
      run.add_step!(kind: 'llm_call', name: 'google/gemini-3.1-flash-lite', cost_usd: 0.000321, duration_ms: 1_800)

      get "/super_admin/automato_agents/runs/#{run.id}"

      expect(response).to have_http_status(:success)
      body = response.body
      expect(body).to include('Turn #', 'Knowledge search', 'Model call', 'google/gemini-3.1-flash-lite', '120 ms',
                              'Vocês abrem sábado?', '0.71', 'RubyLLM::RateLimitError', 'Too many requests', '2000')
      expect(body.index('Knowledge search')).to be < body.index('Model call')
      expect(body).to include("app/accounts/#{account.id}/conversations/#{conversation.display_id}")
    end

    it 'shows each tool call of a run in one readable line' do
      run = create_run
      run.add_step!(kind: 'tool_call', name: 'aplicar_etiqueta', input: { etiqueta: 'acesso' }, output: { status: 'applied', label: 'acesso' })
      run.add_step!(kind: 'tool_call', name: 'aplicar_etiqueta', input: { etiqueta: 'outra' }, output: { status: 'invalid' })
      run.add_step!(kind: 'tool_call', name: 'aplicar_etiqueta', input: { etiqueta: 'acesso' },
                    output: { error: 'ActiveRecord::ActiveRecordError', message: 'labels write failed' })

      get "/super_admin/automato_agents/runs/#{run.id}"

      body = CGI.unescapeHTML(response.body)
      expect(body).to include('Tool', 'Apply label "acesso": applied', 'Apply label "outra": not in the list, nothing applied',
                              'Apply label "acesso": error (ActiveRecord::ActiveRecordError)')
    end

    it 'shows the calls of the actions of 2.2 by what tells them apart, without the text of a note' do
      run = create_run
      run.add_step!(kind: 'tool_call', name: 'escrever_nota_interna', input: { nota: 'Motivo: reembolso' }, output: { status: 'written', chars: 17 })
      run.add_step!(kind: 'tool_call', name: 'definir_atributo', input: { atributo: 'email_compra', valor: 'ana@exemplo.com' },
                    output: { status: 'saved', attribute: 'email_compra', owner: 'contact', value: 'ana@exemplo.com' })
      run.add_step!(kind: 'tool_call', name: 'definir_atributo', input: { atributo: 'quantidade', valor: 'dois' },
                    output: { status: 'invalid_value', attribute: 'quantidade' })
      run.add_step!(kind: 'tool_call', name: 'atualizar_contato', input: { campo: 'email', valor: 'ana@exemplo.com' },
                    output: { status: 'email_taken', field: 'email' })
      run.add_step!(kind: 'tool_call', name: 'definir_prioridade', input: { prioridade: 'urgent' }, output: { status: 'set', priority: 'urgent' })

      get "/super_admin/automato_agents/runs/#{run.id}"

      body = CGI.unescapeHTML(response.body)
      expect(body).to include('Write private note: written', 'Set attribute "email_compra": saved',
                              'Set attribute "quantidade": invalid value, nothing saved',
                              'Update contact "email": email of another contact, nothing saved', 'Set priority "urgent": set')
    end

    it 'tells why the agent was asked again to agree its answer and its handoff, a value the customer did not write and old statuses' do
      run = create_run
      run.add_step!(kind: 'guardrail', name: 'handoff_claim', output: { resposta: 'Passei para a equipe.' })
      run.add_step!(kind: 'guardrail', name: 'handoff_claim_kept', output: { resposta: 'Encaminhei para a equipe.' })
      run.add_step!(kind: 'tool_call', name: 'atualizar_contato', input: { campo: 'email', valor: 'x@exemplo.com' },
                    output: { status: 'not_in_conversation', field: 'email' })
      # statuses of steps recorded before 2.3.2
      run.add_step!(kind: 'tool_call', name: 'registrar_campo', input: { campo: 'email', valor: 'nao_informado' },
                    output: { status: 'declined', field: 'email', attempts: 1, max_attempts: 2 })
      run.add_step!(kind: 'tool_call', name: 'registrar_campo', input: { campo: 'motivo', valor: 'nao_informado' },
                    output: { status: 'not_asked', field: 'motivo' })

      get "/super_admin/automato_agents/runs/#{run.id}"

      body = CGI.unescapeHTML(response.body)
      expect(body).to include(I18n.t('automato_agents.super_admin.runs.guardrails.handoff_claim'),
                              I18n.t('automato_agents.super_admin.runs.guardrails.handoff_claim_kept'),
                              'Update contact "email": a value the customer did not write, nothing done',
                              'Field "email": customer did not give it (1/2)', 'Field "motivo": field not asked yet, nothing recorded')
      expect(body).not_to include('Translation missing')
    end

    it 'links the team page to the runs of the team' do
      get "/super_admin/automato_agents/teams/#{team.id}"

      expect(response.body).to include("/super_admin/automato_agents/runs?team_id=#{team.id}")
    end
  end
end
