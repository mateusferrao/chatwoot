# automato_agents

Camada de agentes de IA do fork Automato. Nasce desligada: cada conta precisa ser habilitada em `AutomatoAgents::AccountSetting`.

- **Design:** [`docs/fork/agentes/design.md`](../docs/fork/agentes/design.md). **Plano da Fase 0:** [`docs/fork/agentes/plano-fase-0.md`](../docs/fork/agentes/plano-fase-0.md).
- **Carregamento:** `automato_agents/app/**` e `automato_agents/lib` estão nos `eager_load_paths` (`config/application.rb`), como o `enterprise/`. Não é engine nem gem.
- **Namespace e tabelas:** tudo em `AutomatoAgents::`; tabelas com prefixo `automato_agents_` (`AutomatoAgents.table_name_prefix`).
- **Migrations:** em `db/migrate` do app (geradas com `bundle exec rails g migration`, com `automato_agents` no nome) e refletidas em `db/schema.rb`. **Toda migration nova do fork entra em [`ops/upstream-sync/fork-migrations.txt`](../ops/upstream-sync/fork-migrations.txt)** e precisa ser reversível: é com essa lista que o sync do upstream regenera o `db/schema.rb` com as nossas tabelas e que `ops/scripts/check-fork-schema.sh` (também no CI) confere o schema ([`docs/fork/atualizar-upstream.md`](../docs/fork/atualizar-upstream.md#dbschemarb-e-as-tabelas-do-fork)).
- **Specs:** `spec/automato_agents/`; factories em `spec/factories/automato_agents/`. Rode na worktree CE (`ops/scripts/strip-enterprise.sh --confirm`).
- **Super Admin:** *Contas com agentes de IA* (liga o módulo da conta e configura modelos, mensagens e orçamento) e *Equipes de agentes* (conta, inboxes, ligada; equipe que já rodou não pode ser apagada, só desligada, para guardar o rastro). Controllers em `app/controllers/super_admin/automato_agents/`, dashboards em `app/dashboards/automato_agents/`, campos próprios (inboxes, política de orçamento) em `app/fields/` com parciais em `app/views/fields/` (lá também fica o form do `Field::Number`, com o estilo dos inputs do Super Admin) (essa pasta de views só entra no lookup desses controllers e não é varrida pelo Tailwind: use só classes que já aparecem em `app/views`). Textos em `config/locales/automato_agents.{en,pt_BR}.yml`.

## Espera do agente (debounce)

No WhatsApp é comum o cliente escrever frase por frase, com 5 a 10 s entre as mensagens. Para responder a tudo de uma vez, o agente espera antes de rodar o turno:

- Cada mensagem recebida numa conversa atendida grava um token novo no Redis e agenda um `TurnJob` com atraso de `debounce_seconds` (`AutomatoAgents::TurnScheduler`). Só o job com o último token roda o turno; os anteriores são descartados. Assim, mensagens que chegam dentro da espera entram no mesmo turno.
- `debounce_seconds` fica em `AutomatoAgents::AccountSetting` (Super Admin → *Contas com agentes de IA* → *Espera do agente (segundos)*): inteiro de **1 a 60**, padrão **8**. Conta sem registro usa o padrão.
- O atraso efetivo fica entre `debounce_seconds` e cerca de `debounce_seconds + 5` s: o Sidekiq só confere os jobs agendados a cada ~5 s (poller de jobs agendados).
- Esperas maiores agrupam melhor as rajadas, mas atrasam a resposta. Com 4 s (o valor fixo anterior), uma mensagem que chega 6,4 s depois da anterior vira um segundo turno, com duas respostas.
- Custo: uma consulta a mais por mensagem recebida em conversa atendida (a leitura da configuração). Mensagens fora do módulo não consultam nada.

## Rede de segurança (`AutomatoAgents::ReconcileJob`)

Roda a cada 2 min, agendado pelo sidekiq-cron numa fila do Sidekiq **principal** (`scheduled_jobs`). Por isso funciona mesmo com o serviço `chatwoot-agents` parado. O registro fica em `config/initializers/automato_agents.rb`, e não no `config/schedule.yml` do upstream; a fonte própria (`source: 'automato_agents'`) e o `load_from_hash` **sem** `!` garantem que os jobs do upstream não sejam apagados.

- **Run abandonado:** um run `running` há mais de 10 min (worker morto no meio do turno) fecha como `failed`, com `error_class` `Abandoned`.
- **Conversa parada:** uma conversa `pending` no bot de uma equipe (ligada ou não), cuja mensagem mais antiga do cliente sem resposta passou de 5 min, recebe a mensagem de falha da conta e vai para humanos (`bot_handoff!`). Isso cobre o turno perdido por serviço parado, OOM ou retries esgotados.

## Mensagens sem texto

Enquanto a porta Media (fatia 1.4) não chega, um turno cujas mensagens não têm texto (áudio, imagem, documento, figurinha) não chama a IA. Ele responde com `unsupported_input_message` (Super Admin → *Mensagem para mensagens sem texto*), registra o step `unsupported_input` e **mantém a conversa com o agente**.
