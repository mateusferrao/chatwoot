# Go-live de uma conta com agente de IA

Roteiro para colocar o agente de IA atendendo numa conta: primeiro a conta laboratório, depois cada cliente. Tudo é feito pelo **Super Admin** (`https://crm.automato.pro/super_admin`), sem código. Os detalhes de cada tela estão em [`automato_agents/README.md`](../../../automato_agents/README.md).

O Super Admin só existe em inglês. As telas usadas aqui:
- *AI agents accounts* (contas com agentes de IA);
- *Agent teams* (equipes);
- *Agent versions* (versões);
- *Knowledge base*;
- *Playground*;
- *Agent turns* (turnos);
- *AI costs* (custos).

## 0. Pré-requisitos da instalação (uma vez)

- [ ] Os serviços `chatwoot-rails`, `chatwoot-sidekiq` e `chatwoot-agents` estão na mesma imagem e saudáveis ([`deploy-easypanel.md`](../deploy-easypanel.md)).
- [ ] `AUTOMATO_AGENTS_OPENROUTER_API_KEY` está nos três serviços. A chave é da Automato; o custo aparece em *AI costs*.
- [x] No banco, `ALTER DATABASE chatwoot SET hnsw.iterative_scan = relaxed_order;` (**aplicado em 22/12/2026**, com o `chatwoot-agents` reiniciado). Sem isso, a busca por significado de uma equipe pode voltar com menos trechos quando o índice tiver trechos de várias equipes. Numa instalação nova, rode antes da segunda conta com base de conhecimento. Ver *Busca e uso nas respostas* no README do módulo.

## 1. Conta e número

1. Crie a conta do cliente no Chatwoot (Super Admin → *Accounts*), com *Locale* **pt_BR** (esse formulário não aplica o `DEFAULT_LOCALE`), e os usuários dela.
2. Conecte o número de WhatsApp na conta (Configurações → Caixas de entrada → WhatsApp Cloud), seguindo [`whatsapp.md`](../whatsapp.md).
   - O número **não pode** estar em outro sistema (automato-api, Evolution).
   - Mande uma mensagem de teste e confira que a conversa aparece.
3. Na caixa, defina o **horário de atendimento**, se a regra "fora do horário" for usada.
4. Defina os **membros da caixa**: só agentes confirmados e membros das caixas da equipe, ou administradores, podem ser destino de passagem.

## 2. Configuração do agente (Super Admin)

1. ***AI agents accounts* → New:** escolha a conta e deixe **desligada** por enquanto. Preencha:
   - modelos (padrão e econômico) e modelo de mídia;
   - mensagens de falha, de orçamento estourado e de mensagem sem texto;
   - orçamento mensal (R$) e política ao estourar;
   - câmbio e **spread** (margem da Automato; vale para os lançamentos dali em diante);
   - histórico e espera.
2. ***Agent teams* → New:** nome, conta e a caixa de WhatsApp, **desligada**.
3. ***Knowledge base*** (botão na página da equipe):
   - cadastre os arquivos (PDF, DOCX, XLSX, TXT, CSV) e as perguntas frequentes;
   - espere todas ficarem **Ready**;
   - abra cada fonte e confira o texto extraído: tabelas, preços e nomes.
4. ***Configure agent*** (página da equipe): nome visível, persona, tom, instruções, saudação, limite de caracteres e **passagem para humano** (regras, mensagens e destinos).
   - Salve como **rascunho** (*Save as draft*).
   - As instruções do cliente não devem prometer retorno nem "vou chamar alguém": a plataforma cuida disso pelas regras de passagem.

## 3. Teste no playground (antes de ligar)

Na versão em rascunho → *Try in the playground*. Para cada item abaixo, confira a resposta e, embaixo dela, os trechos usados, o custo e o turno:

| # | Mensagem (como o cliente) | Esperado |
|---|---|---|
| 1 | "Oi" | Saudação da versão, uma vez só |
| 2 | Pergunta coberta pela base (preço, prazo, endereço) | Resposta fiel ao trecho, sem inventar |
| 3 | Pergunta que **não** está na base | Segue a orientação "não sei" da conta, ou passa pela regra `unknown_answer`; nunca inventa nem promete retorno |
| 4 | "Quero falar com um atendente" | Passagem simulada para o destino certo, com a mensagem configurada |
| 5 | Tema sensível da lista, se houver | Passagem pela regra de tema sensível |
| 6 | Áudio, imagem e PDF | O anexo vira texto (aparece na mensagem) e a resposta o usa |
| 7 | "Me manda em tabela" | Lista com hífen, sem tabela e sem comentar o formato |
| 8 | Mensagem longa e um assunto fora da empresa | Resposta curta; recusa gentil e volta ao assunto |

Ajuste a versão e repita até passar.
- **Ativar o rascunho** cria a versão ativa.
- Custo do playground: fica no ledger, mas **fora do orçamento e da cobrança**.

## 4. Ligar

1. ***AI agents accounts*:** **ligue** a conta (*Agents module enabled*).
2. **Equipe:** **ligue** a equipe. A partir daqui, as conversas novas da caixa nascem com o agente.
3. Teste real pelo WhatsApp com um número da Automato: repita os itens 1–4. Use um contato novo para cada teste de passagem, porque a conversa passada sai do bot.
4. Confira em *Agent turns*: turnos `Succeeded`, passos e custo.
5. Confira em *AI costs*: zero em *Calls without a known cost* e em *Calls with a cost and no charge*.

## 5. Primeiros dias

- **Diário:**
  - *Agent turns* filtrados por status **Failed**: abra cada um e veja o erro;
  - as conversas passadas para humanos (regra e motivo);
  - o gasto em *AI costs* contra o orçamento.
- **Qualidade:** leia algumas conversas por dia. Se houver resposta errada, ajuste a versão ou a base e teste no playground antes de ativar.
- **Cliente:** combine com ele quem atende as passagens (destino das regras) e em que horário.

## Rollback

| Situação | Ação | Efeito |
|---|---|---|
| Agente respondendo mal | Ative a versão anterior (*Agent versions* → *Restore this version*) | Vale no próximo turno |
| Parar o agente na conta | Desligue a **equipe** | As conversas pendentes com o bot vão para humanos na hora |
| Parar tudo da conta | Desligue a **conta** em *AI agents accounts* | Idem, para todas as equipes |
| Gasto fora do esperado | Baixe o orçamento ou mude a política para "Passar para humanos" | Vale no próximo turno |
