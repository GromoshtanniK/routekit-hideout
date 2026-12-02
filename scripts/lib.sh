#!/usr/bin/env bash
# Общие функции для серверных скриптов. Не запускается напрямую.

# Окружение скриптов: строгий режим + server.env рядом
set -euo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SELF_DIR/../server.env"

# Парсер server.env: поддерживает инлайн-комментарии после значения
# (plain `source` съел бы "# коммент" как часть значения)
load_env_file() {
  local line k v
  [ -f "$ENV_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    case "$line" in *=*) ;; *) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    case "$k" in ''|*[!A-Za-z0-9_]*) continue ;; esac
    eval "$k=\"\$v\""
  done < "$ENV_FILE"
  return 0
}
load_env_file

# Дефолты: чтобы в server.env можно было держать только SERVER_HOST и DOMAIN
if [ -n "${DOMAIN:-}" ] && [ -z "${ACME_EMAIL:-}" ]; then
  ACME_EMAIL="admin@${DOMAIN}"
fi
FIRST_CLIENT_EMAIL="${FIRST_CLIENT_EMAIL:-main}"

stage() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
info()  { printf '    %s\n' "$*"; }
ok()    { printf '    \033[32mOK\033[0m  %s\n' "$*"; }
warn()  { printf '    \033[33m!!\033[0m  %s\n' "$*"; }
fail()  { printf '    \033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

# need_var ИМЯ — упасть, если переменная пустая
need_var() {
  eval "val=\${$1:-}"
  [ -n "$val" ] || fail "переменная $1 не задана в server.env"
}
