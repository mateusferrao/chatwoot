# Fase 2 (agente que faz coisas): plano de implementação

> **Execução:** o mesmo ciclo da Fase 1 (seção E do [design](design.md)), por tamanho de fatia:
> - **P e M:** implementadas direto, com specs focadas e CI;
> - **G:** implementador, revisor independente e correção.
>
> Deploy em produção a cada fatia ou grupo concluído.

**Objetivo:** o agente passa a **agir**, e não só responder. Ele:
- aplica etiquetas, notas, atributos e prioridade no Chatwoot;
- conduz formulários com campos validados em código;
- chama sistemas externos;
- divide o trabalho entre especialistas.

Tudo isso continua configurado pela Automato no Super Admin. As telas para o próprio cliente vêm no fim da fase.

**Caso de referência: o filtro inicial da Bettina**, a primeira cliente prevista. A proposta está na base da conta Automato, fonte #1. A IA faz só a triagem:
1. pede o e-mail de compra e confere o formato;
2. pergunta o motivo, entre 6 opções, e pede um resumo curto;
3. aplica a etiqueta da categoria e escreve uma nota interna num formato fixo;
4. passa a conversa para a Diana, com prioridade para:
   - cancelamento e reembolso;
   - menção a Procon, Reclame Aqui ou advogado;
   - quem diz que já chamou antes.

As primeiras fatias são as que esse caso precisa: ferramentas no turno, ações no Chatwoot e o procedimento-formulário. A agenda (Clinicorp) vem depois, porque depende de credenciais de teste.

**Base:** a Fase 1 em produção.
- O turno faz uma chamada de chat com resposta estruturada (`Agents::Reply`: `resposta` e `passagem`), sem ferramentas (`Agents::Execution::MAX_TURNS = 1`).
- `AgentVersion` versiona a configuração.
- O playground e o rastro (`runs`/`steps`) ficam no Super Admin.

## Restrições globais (valem para todas as fatias)
- As das Fases 0 e 1 continuam valendo:
  - namespace, prefixo de tabela e specs em `spec/automato_agents/`;
  - nada em `enterprise/`;
  - modelos configuráveis;
  - todo custo no ledger;
  - conteúdo de terceiros como dado delimitado.
- **Ação com efeito colateral:** passa por código nosso que valida os argumentos do modelo contra a configuração da versão (lista de etiquetas, de atributos e de destinos). O modelo nunca escolhe um valor fora da lista.
- **Playground:** as ações são **simuladas**. Ficam gravadas como step com `simulated: true` e nada é aplicado. É o mesmo padrão da passagem simulada da 1.9.
- **Rastro:** cada chamada de ferramenta vira um step `tool_call`, com entrada, saída, duração e erro.
- **Tempo do turno:** com ferramentas, o turno faz mais de uma chamada ao modelo. Ele continua dentro do orçamento de tempo do lock da conversa (`Llm::OpenRouterProvider`), com um limite de chamadas por turno.

## Fatias

### 2.1 (M) Ferramentas no turno
- **Spike, já feito em 22/12/2026** (chamada real, ferramenta de etiqueta e resposta em JSON):
  - `google/gemini-3.1-flash-lite`, o modelo padrão: chama a ferramenta com o argumento certo e devolve o JSON (4/4);
  - `google/gemini-2.5-flash-lite`, o modelo econômico padrão: **recusa ferramentas junto com o formato JSON** ("use a Gemini 3 model").
- **Decidido em 22/12/2026, por A/B** com o prompt real da Ana: 10 mensagens (pedido de humano, "não sei", tema sensível e conversa normal), 2 vezes cada.

  | Passagem | Modelo | Acertos |
  |---|---|---|
  | JSON (como hoje) | 3.1-flash-lite | 18/20 |
  | Ferramenta `passar_para_pessoa` | 3.1-flash-lite | 18/20 (os mesmos 2 erros) |
  | Ferramenta `passar_para_pessoa` | 2.5-flash-lite | 8/20: não chama a ferramenta e dá erros 503 |

  - A passagem **continua no JSON**: a troca não melhora nada no Gemini 3, e o 2.5 é ruim com ferramentas de qualquer jeito.
  - Uma conta cujas equipes usam ações precisa de um modelo econômico que aceite ferramentas junto com o JSON (Gemini 3). Com outro, o turno falha e cai no caminho de falha: mensagem padrão e passagem.
- `Agents::Execution` com `max_turns` > 1 e um limite configurável de chamadas de ferramenta por turno; cada chamada vira um step `tool_call`.
- Um registro de ferramentas do módulo: cada ferramenta declara nome, descrição, parâmetros e se tem efeito colateral. A versão do agente liga ou desliga cada uma.
- O playground mostra as chamadas de ferramenta no turno.

### 2.2 (M) Ações no Chatwoot
Ferramentas ligadas por versão, cada uma com a sua lista permitida:
- **Etiqueta:** só as etiquetas da conta escolhidas na versão.
- **Nota interna:** mensagem privada na conversa; o atendente vê, o cliente não.
- **Atributos:** da conversa ou do contato, só as chaves escolhidas na versão (custom attributes da conta).
- **Dados do contato:** e-mail e nome. O e-mail passa pela validação do próprio Chatwoot.
- **Prioridade da conversa:** os valores do Chatwoot (`urgent`, `high`, `medium`, `low`).

Os serviços e modelos do Chatwoot fazem a ação, nunca a API HTTP. A ação é registrada na conversa como feita pelo bot da equipe.

### 2.3 (G) Procedimento-formulário
- Definido na versão: nome, quando começa (descrição para o modelo), campos e o que fazer ao concluir.
- **Campo:** nome, pergunta, tipo, obrigatório e número de tentativas. Os tipos são:
  - e-mail, telefone e CPF, com dígito verificador;
  - texto curto;
  - opção, de uma lista.
- **Validação em código.** O valor válido fica em `ConversationState`, como fato confirmado. Um campo já informado não é perguntado de novo. Depois das tentativas, o campo segue como "não informado".
- **Ao concluir**, ações configuradas, executadas pelo código e não pelo modelo:
  - etiqueta por opção;
  - nota interna com modelo de texto (`{{email}}`, `{{motivo}}`, `{{resumo}}`, …);
  - prioridade por regra;
  - passagem para o destino configurado.
- O procedimento pertence à conversa: um desvio de assunto não o perde.
- **Prova:** o filtro da Bettina configurado só no Super Admin passa no playground e num teste pelo WhatsApp.

### 2.4 (M) Painel "o que o agente fez" na conversa
- No painel lateral da conversa, no dashboard: os campos coletados, as ações feitas e os passos de cada turno.
- Administradores veem o detalhe; atendentes, o resumo.
- Botões para pausar o agente e devolver a conversa ao agente.

### 2.5 (G) Ferramentas HTTP
- Definição no Super Admin: URL, método, cabeçalhos, esquema dos parâmetros, timeout e mapeamento da resposta.
- **Credenciais criptografadas** (Active Record encryption).
- **Proteção SSRF própria:** bloqueia rede privada, loopback, link-local e redirecionamentos para eles.
- Modo simulado no playground, com resposta de exemplo.
- Custo e duração no rastro; a resposta entra no prompt como dado.

### 2.6 (G) Especialistas
- Vários especialistas por equipe, com `ai-agents`:
  - **transferir** passa a conversa a outro especialista;
  - **consultar** pergunta a outro e volta.
- Cada especialista tem persona, instruções, ferramentas e escopo da base próprios. A persona pode ser visível ou não.
- Limite de passagens por turno. O especialista ativo fica salvo na conversa.

### 2.7 (G) Procedimento em etapas
- Máquina de estados declarada na versão, com dois tipos de passo:
  - determinístico (o código chama a ferramenta);
  - de IA.
- Pode ter ramos por condição, pergunta em lista do WhatsApp, aprovação humana, espera e retomada.

### 2.8 (M) Clinicorp
- Spike da API com credenciais de teste: autenticação, horários livres, agendar, remarcar e cancelar.
- Depois, as ferramentas e uma configuração de referência para clínica com agendamento.
- **Depende de:** credenciais de teste do Clinicorp.

### 2.9 (G) Telas para o cliente
- Configurações → Agentes de IA, dentro do Chatwoot, com permissão por campo (`field_policies`).
- Rascunho, publicar, versões, diff e rollback.

### 2.10 (P) Uso e custo para o cliente
- Tela da conta com o gasto do mês pelo valor cobrado, por tipo, e o orçamento.

## Ordem
1. 2.1 → 2.2 → 2.3: o filtro da Bettina no ar.
2. 2.4: o atendente vê o que o agente fez.
3. 2.5 → 2.6 → 2.7.
4. 2.8, quando houver credenciais do Clinicorp.
5. 2.9 → 2.10.
