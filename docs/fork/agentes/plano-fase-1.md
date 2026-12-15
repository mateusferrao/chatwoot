# Fase 1 (agente que atende bem): plano de implementação

> **Execução:** usa o ciclo por tamanho de fatia (P, M ou G) da seção E do [design](design.md). P e M são implementadas direto, com specs focadas e CI. G tem implementador, revisor independente e correção. Fatias P podem ir juntas no mesmo PR e na mesma imagem.

**Objetivo:** um agente por equipe que atende bem no WhatsApp. Ele:
- responde com a base de conhecimento da conta;
- entende texto, áudio, imagem e documentos;
- passa a conversa para humanos por regras configuráveis;
- registra todo custo, com spread por conta.

Configuração e base são editadas só pela Automato, no Super Admin. Ações em sistemas externos ficam para a Fase 2.

**Base:** a Fase 0 em produção (`automato_agents/`, fila `automato_agents` no serviço `chatwoot-agents`, `ruby_llm` 2.1.1 via OpenRouter, ledger `usage_entries`, Super Admin em Administrate).

## Restrições globais (valem para todas as fatias)
- As da Fase 0 continuam valendo: namespace, prefixo de tabela, `spec/automato_agents/`, nada em `enterprise/`, migrations em `ops/upstream-sync/fork-migrations.txt` e arquivo do upstream alterado registrado em `ops/upstream-sync/`.
- **Modelos:** todos configuráveis em `AccountSetting`, nunca fixos no código. Os padrões são os decididos em 15/12 (design, Fase 1).
- **Custo:** toda chamada paga grava `UsageEntry` com `kind`.
- **Conteúdo:** o que vem do cliente, da base ou de arquivos entra no prompt como **dado delimitado**, nunca como instrução.
- **Textos ao cliente final:** em configuração, com padrão em pt-BR.

## Fatias

### 1.1 (P) Robustez antes de cliente real
- **Rede de segurança:** `AutomatoAgents::ReconcileJob`.
  - Agendado a cada 2 min pelo sidekiq-cron, numa fila do Sidekiq **principal** (`scheduled_jobs`), registrado no initializer do módulo com `source: 'automato_agents'`. Assim não toca no `config/schedule.yml` e continua funcionando com o `chatwoot-agents` parado.
  - Runs `running` há mais de 10 min → `failed` (`error_class` `Abandoned`).
  - Conversas `pending` com o bot de uma equipe, cuja última mensagem do cliente sem resposta tem mais de 5 min → mensagem padrão + `bot_handoff!`.
  - Volume limitado às inboxes com equipe e em lotes.
- **Mídia sem texto:**
  - nova coluna `AccountSetting#unsupported_input_message`, com padrão pedindo para escrever em texto;
  - o turno responde com ela, com step `unsupported_input` e run `succeeded`, e **não** passa para humano.
  - É provisório até a 1.4.

### 1.2 (M) Configuração do agente com versões
- Campos da equipe:
  - nome visível, persona, tom, instruções e saudação;
  - limite de tamanho da resposta;
  - modelo (do catálogo da conta).
- Cada salvamento no Super Admin cria `AutomatoAgents::AgentVersion`, imutável, com autor, data e nota. A equipe aponta para a versão ativa.
- Ação "restaurar esta versão".
- O turno passa a usar a versão ativa no lugar do `EchoBuilder`.

### 1.3 (P) Histórico com resumo
- O turno manda as últimas N mensagens públicas com papéis (cliente, agente, humano), não só as não respondidas.
- Acima de um limite, um resumo incremental guardado em `ConversationState` substitui as mais antigas.
- O custo do resumo entra no ledger (`kind` `summary`).

### 1.4 (G) Porta Media: qualquer mensagem vira texto
- **Spike primeiro:**
  - testar o OGG/Opus real do WhatsApp com o modelo de mídia padrão via OpenRouter;
  - testar o OCR da Mistral, verificando se o `usage.cost` do OpenRouter inclui a taxa;
  - medir o custo por minuto e por página.
- **Conversão:** `AutomatoAgents::Media::Converter`, por tipo.
  - Áudio → transcrição, gravada em `attachment.meta['transcribed_text']`. Se o spike reprovar, usar um STT dedicado.
  - Imagem → descrição.
  - PDF → OCR da Mistral.
  - DOCX/XLSX → leitor próprio com `rubyzip` + Nokogiri, com limites contra zip bomb. A gem nova é registrada no `theirs-paths`.
  - TXT/CSV → texto.
- Cada anexo é convertido uma vez. Limites de tamanho, duração e páginas ficam na `AccountSetting`.
- O que estiver fora do limite ou não for suportado → mensagem configurável.
- Modelo de mídia e engine de PDF configuráveis. Custos com `kind` próprio.

### 1.5 (G) Base de conhecimento: ingestão
- Modelos:
  - `KnowledgeSource`: `kind` `file` ou `faq`, título, status (processando, pronto ou erro), arquivo no Active Storage;
  - `KnowledgeChunk`: texto, posição, metadados, `embedding vector(1536)`, `embedding_model` e `tsvector` em português.
- `IngestJob`, na fila `automato_agents`: extrai pela porta Media, divide em trechos com sobreposição, gera embeddings em lote e grava. Índices HNSW e GIN.
- Super Admin: CRUD de fontes e FAQ, reprocessar e apagar.
- Trocar o modelo de embedding marca a base para reindexar.

### 1.6 (M) Resposta com base
- Busca híbrida: vetor + full-text, com fusão por rank recíproco, top-k e limiar.
- Os trechos entram como dado delimitado, com fonte.
- Guardrail: preço, prazo e política só se vierem de um trecho; sem trecho, a resposta "não sei" é configurável.
- Os trechos usados ficam gravados no step.

### 1.7 (M) Passagem para humano configurável
- Regras na versão do agente:
  - pedido explícito do cliente;
  - "não sei" (na 1ª vez ou depois de N);
  - lista de temas sensíveis;
  - fora do horário, reaproveitando `Inbox#working_hours`.
- Para cada regra: mensagem e destino (time ou agente).
- A decisão é uma saída estruturada do modelo, mais as regras determinísticas (horário).

### 1.8 (P) Formato WhatsApp
- Markdown → formatação do WhatsApp.
- Quebra de respostas longas.
- Sem tabelas.

### 1.9 (M) Playground no Super Admin
- Conversa de teste contra a versão ativa ou um rascunho, sem WhatsApp, com anexos.
- Mostra os trechos usados, os passos e o custo.

### 1.10 (P) Rastro no Super Admin
- Runs e steps por conversa, somente leitura.
- Filtros por conta, status e período.

### 1.11 (M) Custos e spread
- Na `UsageEntry`: `kind` completo e `billed_cost_brl`. O valor cobrado é o custo real × (1 + `AccountSetting#spread_percent`) × câmbio.
- O valor fica congelado na entrada, para que mudar o spread não reescreva o passado.
- Relatório por conta, período e tipo no Super Admin.
- O orçamento passa a usar o custo cobrado ou o real; decidir com o usuário na fatia.

### 1.12 (P) Go-live
- Conta laboratório com base real.
- Depois, o primeiro cliente só atendendo.
- Runbook em `docs/fork/deploy-easypanel.md`.

## Ordem e agrupamento
1. 1.1 sozinha (corrige riscos de produção).
2. 1.2 e 1.3.
3. 1.4: o spike vem antes do código.
4. 1.5 e 1.6.
5. 1.7, 1.8 e 1.10 (P/M agrupáveis).
6. 1.9 e 1.11.
7. 1.12.

Deploy em produção a cada grupo concluído, avisando o usuário antes.
