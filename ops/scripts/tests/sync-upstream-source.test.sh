#!/usr/bin/env bash
# Teste do ops/scripts/sync-upstream.sh (opção --source, uso padrão e resolução dos
# conflitos previstos: removed/ours/theirs e arquivos compartilhados de shared-paths.txt).
# Autocontido: roda em diretório temporário, sem rede e sem tocar no repositório real.
#
# Uso: bash ops/scripts/tests/sync-upstream-source.test.sh
set -uo pipefail

real_script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/sync-upstream.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Isola do git/hooks do usuário.
export HOME="$work/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=teste GIT_AUTHOR_EMAIL=teste@example.com
export GIT_COMMITTER_NAME=teste GIT_COMMITTER_EMAIL=teste@example.com

failures=0
pass() { echo "OK     $1"; }
fail() { echo "FALHOU $1 ($2)"; failures=$((failures + 1)); }

# --- upstream sintético: v1.0.0, v1.1.0 e v1.2.0 -------------------------------
upstream="$work/upstream"
git init -q -b main "$upstream"
(
  cd "$upstream"
  mkdir -p config
  echo "um"      > removed.txt
  echo "um"      > ours.txt
  echo "um"      > app.txt
  printf 'draw do\n  a\n  b\n  c\n  d\n  e\n  f\nend\n' > config/routes.rb
  printf 'boot\n  x\n  y\n  z\n  w\nfim\n'                 > config/application.rb
  git add -A && git commit -q -m "v1.0.0" && git tag v1.0.0
)

# --- fork sintético, clonado do upstream na v1.0.0 -----------------------------
fork_template="$work/fork-template"
git clone -q "$upstream" "$fork_template"
(
  cd "$fork_template"
  git remote remove origin
  mkdir -p ops/scripts ops/upstream-sync
  cp "$real_script" ops/scripts/sync-upstream.sh
  printf '# removidos\nremoved.txt\n' > ops/upstream-sync/removed-paths.txt
  # config/routes.rb também em ours-paths: prova que shared-paths prevalece (sem --ours).
  printf '# nossos\nours.txt\nconfig/routes.rb\n' > ops/upstream-sync/ours-paths.txt
  printf '# deles\n'                 > ops/upstream-sync/theirs-paths.txt
  printf '# compartilhados\nconfig/routes.rb\nconfig/application.rb\n' > ops/upstream-sync/shared-paths.txt
  echo "v1.0.0" > ops/UPSTREAM_VERSION
  git rm -q removed.txt
  echo "fork" > ours.txt
  sed -i 's/^  c$/  c\n  fork_route/' config/routes.rb
  sed -i 's/^  x$/  x\n  fork_config/' config/application.rb
  git add -A && git commit -q -m "fork"
)

# --- upstream avança para v1.1.0 e v1.2.0 e vira bundle ------------------------
# v1.1.0 muda os arquivos compartilhados LONGE das linhas do fork (merge automático).
# v1.2.0 muda config/routes.rb COLADO na linha do fork (conflito) e de novo ours.txt.
(
  cd "$upstream"
  echo "dois" > removed.txt
  echo "dois" > ours.txt
  echo "dois" > app.txt
  sed -i 's/^draw do$/draw do\n  upstream_route_nova/' config/routes.rb
  sed -i 's/^fim$/  upstream_config_nova\nfim/' config/application.rb
  git add -A && git commit -q -m "v1.1.0" && git tag v1.1.0
  echo "tres" > ours.txt
  sed -i 's/^  c$/  c_mudado_pelo_upstream/' config/routes.rb
  git add -A && git commit -q -m "v1.2.0" && git tag v1.2.0
  git bundle create "$work/upstream.bundle" --all 2>/dev/null
)

new_fork() {
  local dest="$work/fork-$1"
  git clone -q "$fork_template" "$dest"
  echo "$dest"
}

# 1) --source <bundle> com sucesso
fork="$(new_fork bundle)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/upstream.bundle" v1.1.0 2>&1)"; code=$?
branch="$(git -C "$fork" rev-parse --abbrev-ref HEAD)"
version="$(tr -d '[:space:]' < "$fork/ops/UPSTREAM_VERSION")"
if [[ $code -eq 0 && "$branch" == "sync/upstream-v1.1.0" && "$version" == "v1.1.0" \
      && ! -e "$fork/removed.txt" && "$(cat "$fork/ours.txt")" == "fork" && "$(cat "$fork/app.txt")" == "dois" ]]; then
  pass "--source <bundle> atualiza para v1.1.0"
else
  fail "--source <bundle> atualiza para v1.1.0" "exit=$code branch=$branch versão=$version: $out"
fi

# 1a) compartilhados sem conflito: o merge junta os dois lados e o checklist os lista
checklist="${out#*CHECKLIST DE REVISÃO}"
shared_section="${checklist#*Arquivos compartilhados com o fork que o upstream alterou}"
shared_section="${shared_section%%-- Migrations novas*}"
if grep -qx '  upstream_route_nova' "$fork/config/routes.rb" && grep -qx '  fork_route' "$fork/config/routes.rb" \
    && grep -qx '  upstream_config_nova' "$fork/config/application.rb" && grep -qx '  fork_config' "$fork/config/application.rb" \
    && [[ "$shared_section" == *"config/routes.rb"* && "$shared_section" == *"config/application.rb"* ]]; then
  pass "compartilhados sem conflito: junta upstream + fork e o checklist pede conferência"
else
  fail "compartilhados sem conflito: junta upstream + fork e o checklist pede conferência" "$out"
fi

# 1b) não cria o remote upstream ao usar bundle
if git -C "$fork" remote get-url upstream >/dev/null 2>&1; then
  fail "--source <bundle> não cria remote upstream" "remote criado"
else
  pass "--source <bundle> não cria remote upstream"
fi

# 2) bundle inexistente
fork="$(new_fork missing)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/nao-existe.bundle" v1.1.0 2>&1)"; code=$?
if [[ $code -ne 0 && "$out" == *"não encontrado"* ]]; then
  pass "--source com arquivo inexistente falha com mensagem"
else
  fail "--source com arquivo inexistente falha com mensagem" "exit=$code: $out"
fi

# 3) tag que não existe no bundle
fork="$(new_fork notag)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/upstream.bundle" v9.9.9 2>&1)"; code=$?
if [[ $code -ne 0 ]]; then
  pass "tag inexistente no bundle falha"
else
  fail "tag inexistente no bundle falha" "exit=$code: $out"
fi

# 4) arquivo que não é bundle
echo "lixo" > "$work/invalido.bundle"
fork="$(new_fork invalid)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/invalido.bundle" v1.1.0 2>&1)"; code=$?
if [[ $code -ne 0 ]]; then
  pass "bundle inválido falha na verificação"
else
  fail "bundle inválido falha na verificação" "exit=$code: $out"
fi

# 5) uso padrão (só <tag>), com remote upstream apontando para o repo local
fork="$(new_fork default)"
git -C "$fork" remote add upstream "$upstream"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh v1.1.0 2>&1)"; code=$?
version="$(tr -d '[:space:]' < "$fork/ops/UPSTREAM_VERSION")"
if [[ $code -eq 0 && "$version" == "v1.1.0" ]]; then
  pass "uso padrão (<tag> sozinha) segue funcionando"
else
  fail "uso padrão (<tag> sozinha) segue funcionando" "exit=$code versão=$version: $out"
fi

# 6) argumentos inválidos
fork="$(new_fork args)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source 2>&1)"; code=$?
if [[ $code -ne 0 && "$out" == *"Uso:"* ]]; then
  pass "--source sem valor mostra o uso"
else
  fail "--source sem valor mostra o uso" "exit=$code: $out"
fi

# 7) conflito em arquivo compartilhado: não usa --ours, deixa os marcadores e para (exit 2);
#    arquivos "do fork" (ours-paths.txt) e removidos seguem resolvidos sozinhos.
fork="$(new_fork shared)"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/upstream.bundle" v1.2.0 2>&1)"; code=$?
unmerged="$(git -C "$fork" diff --name-only --diff-filter=U)"
if [[ $code -eq 2 && "$unmerged" == "config/routes.rb" ]] && grep -q '^<<<<<<<' "$fork/config/routes.rb" \
    && grep -q 'c_mudado_pelo_upstream' "$fork/config/routes.rb" && grep -q 'fork_route' "$fork/config/routes.rb" \
    && grep -qx '  upstream_route_nova' "$fork/config/routes.rb"; then
  pass "conflito em compartilhado fica para resolução manual, com os dois lados no arquivo"
else
  fail "conflito em compartilhado fica para resolução manual, com os dois lados no arquivo" "exit=$code unmerged=$unmerged: $out"
fi

if [[ "$out" == *"NÃO resolvido (compartilhado com o fork): config/routes.rb"* \
      && "$out" == *"Arquivos compartilhados (ops/upstream-sync/shared-paths.txt) em conflito:"$'\n'"   config/routes.rb"* \
      && "$out" == *"NÃO use 'git checkout --ours'"* && "$out" != *"resolvido (versão do fork):   config/routes.rb"* \
      && "$out" == *"AVISO: config/routes.rb está em shared-paths.txt e em ours-paths.txt"* ]]; then
  pass "conflito em compartilhado é sinalizado com instrução clara"
else
  fail "conflito em compartilhado é sinalizado com instrução clara" "$out"
fi

if [[ "$(cat "$fork/ours.txt")" == "fork" && ! -e "$fork/removed.txt" && "$(cat "$fork/app.txt")" == "dois" \
      && "$out" == *"resolvido (versão do fork):   ours.txt"* ]] \
    && [[ -z "$(git -C "$fork" diff --name-only --diff-filter=U -- ours.txt removed.txt)" ]]; then
  pass "arquivos do fork (ours-paths) seguem resolvidos com --ours junto do conflito compartilhado"
else
  fail "arquivos do fork (ours-paths) seguem resolvidos com --ours junto do conflito compartilhado" "$out"
fi

# 8) lista de shared-paths ausente: falha antes de mexer em qualquer coisa
fork="$(new_fork nolist)"
git -C "$fork" rm -q ops/upstream-sync/shared-paths.txt
git -C "$fork" commit -q -m "sem shared-paths"
out="$(cd "$fork" && bash ops/scripts/sync-upstream.sh --source "$work/upstream.bundle" v1.1.0 2>&1)"; code=$?
if [[ $code -eq 1 && "$out" == *"ops/upstream-sync/shared-paths.txt não encontrada"* \
      && "$(git -C "$fork" rev-parse --abbrev-ref HEAD)" != sync/* ]]; then
  pass "sem ops/upstream-sync/shared-paths.txt falha com mensagem"
else
  fail "sem ops/upstream-sync/shared-paths.txt falha com mensagem" "exit=$code: $out"
fi

echo
if [[ $failures -gt 0 ]]; then
  echo "$failures caso(s) falharam."
  exit 1
fi
echo "Todos os casos passaram."
