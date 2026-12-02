#!/usr/bin/env bash
# Внутренняя утилита: залогиниться в панель и дернуть API. Печатает JSON-ответ.
#   api.sh GET  /panel/api/...
#   api.sh POST /panel/api/... '<json>'   (или JSON на stdin вместо аргумента)
. "$(dirname "$0")/lib.sh"

METHOD="${1:?}"; PATH_API="${2:?}"; BODY="${3:-}"
if [ "$BODY" = "-" ]; then BODY="$(cat)"; fi
need_var PANEL_PORT; need_var BASE_PATH
# Схема панели: https, если SSL включен (домен), иначе http
BASE_PATH_NOSLASH="${BASE_PATH%/}"
PANEL_SCHEME="http"
if curl -sk -o /dev/null --max-time 3 "https://127.0.0.1:${PANEL_PORT}${BASE_PATH_NOSLASH}/"; then
  PANEL_SCHEME="https"
fi
BASE="${PANEL_SCHEME}://127.0.0.1:${PANEL_PORT}${BASE_PATH_NOSLASH}"
JAR="$(mktemp)"; chmod 600 "$JAR"; trap 'rm -f "$JAR"' EXIT

# v3.11: CSRF-токен нужен уже на логин — берём заранее (эндпоинт ставит сессионную куку)
CSRF="$(curl -sk -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"

resp="$(curl -sk -b "$JAR" -c "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' \
  -d "{\"username\":\"${PANEL_USER}\",\"password\":\"${PANEL_PASS}\"}" "$BASE/login")"
echo "$resp" | jq -e '.success == true' > /dev/null || { echo "$resp" >&2; exit 1; }

# свежий токен для авторизованной сессии
CSRF="$(curl -sk -b "$JAR" -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"

if [ "$METHOD" = "GET" ]; then
  exec_curl() { curl -sk -b "$JAR" "$BASE$PATH_API"; }
else
  exec_curl() { curl -sk -b "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' -d "$BODY" "$BASE$PATH_API"; }
fi
out="$(exec_curl)"
echo "$out"
echo "$out" | jq -e 'has("success") and (.success == true)' > /dev/null || exit 1
