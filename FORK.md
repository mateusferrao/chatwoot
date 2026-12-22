# Chatwoot — fork Automato

Este repositório é o **fork operacional da Automato** do [Chatwoot](https://github.com/chatwoot/chatwoot), plataforma open source de atendimento omnichannel. Daqui sai a instalação usada no atendimento da operação, em `https://crm.automato.pro`.

> O `README.md` é o original do upstream e foi mantido sem alterações. Tudo que é específico deste fork está neste arquivo e em [`docs/fork/`](docs/fork/).

## Resumo

| Item | Valor |
|---|---|
| Upstream | `github.com/chatwoot/chatwoot` |
| Versão base | ver [`ops/UPSTREAM_VERSION`](ops/UPSTREAM_VERSION) (inicial: **v4.20.1**) |
| Edição | **Community (CE)**, 100% MIT. Sem código Enterprise em produção |
| Idioma | Português do Brasil (`DEFAULT_LOCALE=pt_BR`) |
| Canal ativo | **WhatsApp oficial** (Cloud API da Meta) |
| Hospedagem | Easypanel, projeto `sites`, em `https://crm.automato.pro` ([`docs/fork/deploy-easypanel.md`](docs/fork/deploy-easypanel.md)) |
| Imagem Docker | `ghcr.io/mateusferrao/chatwoot` (gerada pelo workflow **Fork - imagem CE**) |

## Regras do fork

1. **Repositório público: nunca commite segredos.** Nada de `.env` preenchido, tokens, chaves ou senhas. O template sem valores está em [`ops/env/production.env.example`](ops/env/production.env.example).
2. **Não edite `enterprise/`.** A pasta continua versionada só para os merges com o upstream ficarem limpos. A licença dela é proprietária, e ela é removida no build da imagem CE ([`ops/scripts/strip-enterprise.sh`](ops/scripts/strip-enterprise.sh)). Detalhes em [`docs/fork/edicao-ce.md`](docs/fork/edicao-ce.md).
3. **Mínimo de alterações em arquivos do upstream.** Customizações vão em arquivos novos (`ops/`, `docs/fork/`, `lib/fork/`, `lib/tasks/fork_*.rake`). Se for inevitável alterar algumas linhas de um arquivo do upstream, registre em [`ops/upstream-sync/shared-paths.txt`](ops/upstream-sync/shared-paths.txt) (conflito nele é resolvido à mão). Só se o fork reescreveu o arquivo inteiro, registre em [`ops/upstream-sync/ours-paths.txt`](ops/upstream-sync/ours-paths.txt) (conflito resolvido com a versão do fork). Se remover, registre em [`ops/upstream-sync/removed-paths.txt`](ops/upstream-sync/removed-paths.txt). Ajuste temporário que o upstream deve absorver (ex.: lockfile): [`ops/upstream-sync/theirs-paths.txt`](ops/upstream-sync/theirs-paths.txt).
4. **Fluxo de branches:**
   - `main` é o que vai para produção. Só recebe código por Pull Request.
   - Features e ajustes: branch própria → PR para `main`.
   - Atualização do upstream: `sync/upstream-<tag>` gerada pelo script → PR para `main` ([`docs/fork/atualizar-upstream.md`](docs/fork/atualizar-upstream.md)).
5. **Títulos de PR em Conventional Commits** (`feat: …`, `fix: …`, `chore: …`, `docs: …`). O workflow `lint_pr.yml` do upstream valida isso.

## O que mudou em relação ao upstream

| Mudança | Por quê |
|---|---|
| Removidos 8 workflows (`deploy_check`, `ghsa-linear-sync`, `lock`, `nightly_installer`, `publish_codespace_image`, `publish_ee_docker`, `publish_foss_docker`, `stale`), `FUNDING.yml` e `.dependabot/` | Eram da operação da Chatwoot Inc. (DockerHub, Linear, review apps Heroku) e aqui falhariam ou agiriam sobre nossas issues |
| `CODEOWNERS` → `@mateusferrao` | O original apontava para funcionários da Chatwoot Inc. |
| Workflow **Fork - imagem CE** | Gera a imagem CE no GitHub Actions, já que a VPS não comporta o build |
| `Gemfile.lock`: `puma` 7.2.3, `rack-protection` 4.2.2, `rack` 3.2.9, `websocket-driver` 0.9.2, `websocket-extensions` 0.3.0, `oauth2` 2.1.0, `image_processing` 2.3.1, `addressable` 2.10.0 e `grpc` 1.86.0 (mais as transitivas mínimas) | Correções de segurança apontadas pelo `bundle-audit` e publicadas depois da v4.20.1. O `develop` do upstream já tem as mesmas versões (exceto `image_processing`, lá em 2.2.2); registrado, com os advisories, em `ops/upstream-sync/theirs-paths.txt` |
| `rails fork:branding:apply` ([`lib/fork/branding.rb`](lib/fork/branding.rb)) | Aplica nome, URL e logos da Automato (na CE não há tela para isso) e remove o "Powered by" do widget e da central de ajuda |
| Workflow **Fork - espelho do upstream** | Guarda semanalmente um git bundle do upstream em Releases do nosso repo, para o fork poder se atualizar se o `chatwoot/chatwoot` sumir ([`docs/fork/independencia-upstream.md`](docs/fork/independencia-upstream.md)) |
| `vendor/fork-mirror/` | Cópia dos pacotes `@chatwoot/*` (npm) e das gems `ai-agents` e `twitty`, publicados pela Chatwoot Inc.; permite gerar a imagem se forem despublicados ([`docs/fork/independencia-upstream.md`](docs/fork/independencia-upstream.md)) |
| `automato_agents/` + 2 linhas em `config/application.rb` | Camada de agentes de IA (namespace `AutomatoAgents`), carregada como o `enterprise/`; nasce desligada por conta. Inclui a porta Media: áudio, imagem, PDF, TXT/CSV e localização viram texto uma vez, com modelo, leitor de PDF e tamanho máximo configuráveis por conta e custo no ledger ([`automato_agents/README.md`](automato_agents/README.md#porta-media-anexos-viram-texto)) |
| Super Admin → **Contas com agentes de IA**, **Equipes de agentes**, **Versões do agente**, **Base de conhecimento**, **Turnos do agente**, **Playground** e **Custos de IA** (`automato_agents/app/controllers/super_admin/`) + linhas em `config/routes.rb`, `app/helpers/super_admin/navigation_helper.rb` e `app/helpers/super_admin/command_bar_helper.rb` | Ligar o módulo por conta, configurá-lo, montar equipes, testar o agente e acompanhar custo e cobrança sem console (o Easypanel não executa comandos em serviços App) |
| `ops/` e `docs/fork/` | Ferramentas e documentação próprias do fork |

Testes e lint do upstream continuam ativos: `run_foss_spec.yml` roda a suíte da edição CE em todo PR.

## Documentação

| Documento | Conteúdo |
|---|---|
| [`docs/fork/edicao-ce.md`](docs/fork/edicao-ce.md) | O que a edição CE não tem, o que é permitido fazer e as alternativas |
| [`docs/fork/whatsapp.md`](docs/fork/whatsapp.md) | WhatsApp oficial: setup manual e Embedded Signup |
| [`docs/fork/deploy-easypanel.md`](docs/fork/deploy-easypanel.md) | Deploy em produção no Easypanel: serviços, healthcheck, pendências (SMTP, S3, backups) |
| [`docs/fork/atualizar-upstream.md`](docs/fork/atualizar-upstream.md) | Como trazer novas versões do Chatwoot |
| [`docs/fork/independencia-upstream.md`](docs/fork/independencia-upstream.md) | Espelho do upstream, atualização a partir dele e o que fazer se o upstream sumir |
| [`docs/fork/agentes/design.md`](docs/fork/agentes/design.md) | Design da equipe de agentes de IA |
| [`docs/fork/agentes/plano-fase-0.md`](docs/fork/agentes/plano-fase-0.md) | Plano de implementação da Fase 0 (fundação) dos agentes |
| [`docs/fork/agentes/plano-fase-1.md`](docs/fork/agentes/plano-fase-1.md) | Plano da Fase 1 (agente que atende bem) |
| [`docs/fork/agentes/plano-fase-2.md`](docs/fork/agentes/plano-fase-2.md) | Plano da Fase 2 (agente que faz coisas) |
| [`docs/fork/agentes/go-live.md`](docs/fork/agentes/go-live.md) | Roteiro para ligar o agente de IA numa conta (configuração, playground, ligar, primeiros dias, rollback) |
| [`docs/fork/canais-futuros.md`](docs/fork/canais-futuros.md) | Instagram/Facebook, e-mail e widget (planejados, não ativos) |

## Comandos úteis

```bash
# Gerar segredos para um ambiente novo (só imprime, não grava)
ops/scripts/generate-secrets.sh

# Trazer uma versão nova do Chatwoot
ops/scripts/sync-upstream.sh v4.21.0

# Idem, a partir do espelho em bundle (se o upstream estiver fora do ar)
ops/scripts/sync-upstream.sh --source chatwoot-upstream.bundle v4.21.0

# Conferir se o db/schema.rb tem as tabelas do fork (Postgres local; também roda no CI)
ops/scripts/check-fork-schema.sh

# Aplicar a marca (no container, depois do primeiro deploy; LOGO_* são opcionais)
BRAND_NAME="Automato" BRAND_URL="https://automato.pro" LOGO_URL="https://.../logo.svg" bundle exec rails fork:branding:apply
```
