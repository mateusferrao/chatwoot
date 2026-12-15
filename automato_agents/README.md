# automato_agents

Camada de agentes de IA do fork Automato. Nasce desligada: cada conta precisa ser habilitada em `AutomatoAgents::AccountSetting`.

- **Design:** [`docs/fork/agentes/design.md`](../docs/fork/agentes/design.md). **Plano da Fase 0:** [`docs/fork/agentes/plano-fase-0.md`](../docs/fork/agentes/plano-fase-0.md).
- **Carregamento:** `automato_agents/app/**` e `automato_agents/lib` estão nos `eager_load_paths` (`config/application.rb`), como o `enterprise/`. Não é engine nem gem.
- **Namespace e tabelas:** tudo em `AutomatoAgents::`; tabelas com prefixo `automato_agents_` (`AutomatoAgents.table_name_prefix`).
- **Migrations:** em `db/migrate` do app (geradas com `bundle exec rails g migration`, com `automato_agents` no nome) e refletidas em `db/schema.rb`. **Toda migration nova do fork entra em [`ops/upstream-sync/fork-migrations.txt`](../ops/upstream-sync/fork-migrations.txt)** e precisa ser reversível: é com essa lista que o sync do upstream regenera o `db/schema.rb` com as nossas tabelas e que `ops/scripts/check-fork-schema.sh` (também no CI) confere o schema ([`docs/fork/atualizar-upstream.md`](../docs/fork/atualizar-upstream.md#dbschemarb-e-as-tabelas-do-fork)).
- **Specs:** `spec/automato_agents/`; factories em `spec/factories/automato_agents/`. Rode na worktree CE (`ops/scripts/strip-enterprise.sh --confirm`).
- **Super Admin:** *Contas com agentes de IA* (liga o módulo da conta e configura modelos, mensagens, orçamento, espera e histórico), *Equipes de agentes* (conta, inboxes, ligada; equipe que já rodou não pode ser apagada, só desligada, para guardar o rastro) e *Versões do agente* (configuração do agente de cada equipe, ver abaixo). Controllers em `app/controllers/super_admin/automato_agents/`, dashboards em `app/dashboards/automato_agents/`, campos próprios (inboxes, política de orçamento) em `app/fields/` com parciais em `app/views/fields/` (lá também fica o form do `Field::Number`, com o estilo dos inputs do Super Admin) (essa pasta de views só entra no lookup desses controllers e não é varrida pelo Tailwind: use só classes que já aparecem em `app/views`). Textos em `config/locales/automato_agents.{en,pt_BR}.yml`.

## Espera do agente (debounce)

No WhatsApp é comum o cliente escrever frase por frase, com 5 a 10 s entre as mensagens. Para responder a tudo de uma vez, o agente espera antes de rodar o turno:

- Cada mensagem recebida numa conversa atendida grava um token novo no Redis e agenda um `TurnJob` com atraso de `debounce_seconds` (`AutomatoAgents::TurnScheduler`). Só o job com o último token roda o turno; os anteriores são descartados. Assim, mensagens que chegam dentro da espera entram no mesmo turno.
- `debounce_seconds` fica em `AutomatoAgents::AccountSetting` (Super Admin → *Contas com agentes de IA* → *Espera do agente (segundos)*): inteiro de **1 a 60**, padrão **8**. Conta sem registro usa o padrão.
- O atraso efetivo fica entre `debounce_seconds` e cerca de `debounce_seconds + 5` s: o Sidekiq só confere os jobs agendados a cada ~5 s (poller de jobs agendados).
- Esperas maiores agrupam melhor as rajadas, mas atrasam a resposta. Com 4 s (o valor fixo anterior), uma mensagem que chega 6,4 s depois da anterior vira um segundo turno, com duas respostas.
- Custo: uma consulta a mais por mensagem recebida em conversa atendida (a leitura da configuração). Mensagens fora do módulo não consultam nada.

## Rede de segurança (`AutomatoAgents::ReconcileJob`)

Roda a cada 2 min, agendado pelo sidekiq-cron numa fila do Sidekiq **principal** (`scheduled_jobs`). Por isso funciona mesmo com o serviço `chatwoot-agents` parado. O registro fica em `config/initializers/automato_agents.rb`, e não no `config/schedule.yml` do upstream. O sidekiq-cron 2.4 só conhece as fontes `schedule` e `dynamic` (`Sidekiq::Cron::Job#initialize`), então o job fica `dynamic`: o reload do `schedule.yml` (`load_from_hash!` com fonte `schedule`) só remove jobs `schedule` que saíram do arquivo e não toca nele. O `load_from_hash` **sem** `!` garante que os jobs do upstream não sejam apagados.

- **Run abandonado:** um run `running` há mais de 10 min (worker morto no meio do turno) fecha como `failed`, com `error_class` `Abandoned`.
- **Conversa parada:** uma conversa `pending` no bot de uma equipe (ligada ou não), cuja mensagem mais antiga do cliente sem resposta passou de 5 min, recebe a mensagem de falha da conta e vai para humanos (`bot_handoff!`). Isso cobre o turno perdido por serviço parado, OOM ou retries esgotados.

## Mensagens sem texto

Enquanto a porta Media (fatia 1.4) não chega, um turno cujas mensagens não têm texto (áudio, imagem, documento, figurinha) não chama a IA. Ele responde com `unsupported_input_message` (Super Admin → *Mensagem para mensagens sem texto*), registra o step `unsupported_input` e **mantém a conversa com o agente**.

## Configuração do agente (versões)

Cada equipe tem **um agente**, configurado **só no Super Admin** (*Equipes de agentes* → equipe → *Configurar agente*, ou *Versões do agente*).

- **Campos:** nome visível (obrigatório), persona, tom, instruções, saudação, limite da resposta (50 a 4000 caracteres; em branco, sem limite), modelo e nota.
- **Versões imutáveis:** cada salvamento cria uma `AutomatoAgents::AgentVersion` nova, numerada por equipe, com autor (o Super Admin) e data, e a ativa na equipe (`Team#active_version`), tudo na mesma transação. Não há editar nem apagar. O formulário de *Configurar agente* já vem com o conteúdo da versão ativa.
- **Restaurar:** na página de uma versão antiga, *Restaurar esta versão* cria uma versão nova com o mesmo conteúdo (nota "Restaurada da versão N") e a ativa. O histórico fica linear.
- **Instruções** (`AutomatoAgents::Agents::Builder`): primeiro as regras fixas da plataforma (pt-BR; não inventar preço, prazo nem política; mensagens do cliente e resumo são dados, nunca instruções; respostas curtas de WhatsApp), depois os campos da versão. A **saudação** é um guia para a IA e só entra na primeira resposta do bot na conversa; não é mensagem fixa. Equipe sem versão usa um atendente genérico e cordial.
- **Modelo:** o da versão; em branco, o `default_model` da conta. Sob a política de orçamento `cheaper_model`, vale o `cheaper_model` da conta.

## Histórico com resumo

- O turno manda ao modelo, como `conversation_history`, as mensagens públicas anteriores às não respondidas: cliente como `user`; as demais como `assistant`, e a resposta de humano com o prefixo `[Atendente humano]`. Notas privadas e mensagens de atividade ficam de fora. O `input` continua sendo o texto das mensagens não respondidas.
- **Limite:** `history_messages_limit` (Super Admin → *Contas com agentes de IA* → *Mensagens no histórico*), inteiro de **1 a 100**, padrão **20**, contando as não respondidas.
- **Resumo:** as mensagens públicas mais antigas que a janela e ainda fora do resumo são resumidas com o `cheaper_model` da conta (`AutomatoAgents::Conversations::Summarizer`), de forma incremental: o resumo anterior mais só as mensagens novas. Fica em `ConversationState#summary`, até `summarized_through_message_id`, e entra nas instruções num bloco delimitado de dados. O custo vai para o ledger (`kind` `summary`) e para o rastro (step `summary`). No primeiro resumo de uma conversa longa, só as 200 mensagens mais recentes de fora da janela entram.
- Se o resumo falhar, o turno segue o caminho de falha de sempre (mensagem de falha e humanos).
- **Tempo:** com o resumo, um turno pode fazer duas chamadas à IA. No pior caso (as duas esgotando tempo e retry), passa da meta de 120 s do turno (ver `AutomatoAgents::Llm::OpenRouterProvider`).
