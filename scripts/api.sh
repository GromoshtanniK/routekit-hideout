#!/usr/bin/env bash
# Внутренняя утилита: залогиниться в панель и дернуть API. Печатает JSON-ответ.
#   api.sh GET  /panel/api/...
#   api.sh POST /panel/api/... '<json>'   (или JSON на stdin вместо аргумента)
. "$(dirname "$0")/lib.sh"

METHOD="${1:?}"; PATH_API="${2:?}"; BODY="${3:-}"
if [ "$BODY" = "-" ]; then BODY="$(cat)"; fi
. "$SELF_DIR/panel-api.sh"
api_login
case "$METHOD" in
  GET) out="$(api_get "$PATH_API")" ;;
  POST) out="$(api_post "$PATH_API" "$BODY")" ;;
  *) fail "неподдерживаемый метод: $METHOD" ;;
esac
echo "$out"
must_ok "$PATH_API" "$out"
