#!/usr/bin/env bash
# Общий код локальных утилит bin/ (macOS, bash 3.2 совместимо)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/bin/lib-profile.sh"
select_profile "$ROOT" || exit 1
[ -f "$PROFILE_ENV" ] || { echo "нет $PROFILE_ENV — сначала bin/generate-config.sh $PROFILE_NAME" >&2; exit 1; }
unset SERVER_HOST DOMAIN PANEL_PORT PANEL_USER PANEL_PASS BASE_PATH SUB_PORT SUB_PATH
unset FIRST_CLIENT_NAME WG_CLIENTS AWG_CLIENTS
# Парсер с поддержкой инлайн-комментариев (plain source не подходит)
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  case "$line" in *=*) ;; *) continue ;; esac
  k="${line%%=*}"; v="${line#*=}"
  k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  case "$k" in ''|*[!A-Za-z0-9_]*) continue ;; esac
  eval "$k=\"\$v\""
done < "$PROFILE_ENV"
: "${SERVER_HOST:?SERVER_HOST не задан в $PROFILE_ENV}"
SSH_USER="${SSH_USER:-root}"
SSH_PORT="${SSH_PORT:-22}"
SSH_DEST="${SSH_USER}@${SERVER_HOST}"

remote() { ssh -p "$SSH_PORT" -o ControlMaster=auto -o ControlPath="${HOME}/.ssh/cm-vpn-%r@%h-%p" -o ControlPersist=10m "$SSH_DEST" "$@"; }
