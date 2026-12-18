# Общие параметры панели. Подключать после lib.sh.
PANEL_BACKEND_PORT="${PANEL_BACKEND_PORT:-2053}"
panel_ports() {
  need_var PANEL_PORT
  need_var SUB_PORT
  local p
  for p in "$PANEL_PORT" "$PANEL_BACKEND_PORT" "$SUB_PORT"; do
    [[ "$p" =~ ^[1-9][0-9]{0,4}$ ]] && (( p <= 65535 )) || fail "некорректный порт панели или подписки"
    case "$p" in
      80|443|"${VLESS_PORT:-443}"|"${SSH_PORT:-22}") fail "конфликт порта панели или подписки $p" ;;
    esac
  done
  [ "$PANEL_PORT" != "$PANEL_BACKEND_PORT" ] || fail "совпадают порты панели"
  [ "$SUB_PORT" != "$PANEL_PORT" ] && [ "$SUB_PORT" != "$PANEL_BACKEND_PORT" ] || fail "конфликт порта подписки"
}

panel_config() {
  need_var DOMAIN
  panel_ports
  need_var SUB_PATH
  need_var BASE_PATH
  [[ "$DOMAIN" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] || fail "некорректный DOMAIN"
  [[ "$BASE_PATH" =~ ^/[a-zA-Z0-9_-]+/$ ]] || fail "ожидается BASE_PATH вида /путь/"
  [[ "$SUB_PATH" =~ ^/[a-zA-Z0-9_-]+/$ ]] || fail "ожидается SUB_PATH вида /путь/"
  CERT="/root/cert/$DOMAIN/fullchain.pem"
  KEYF="/root/cert/$DOMAIN/privkey.pem"
  BASE="https://$DOMAIN:$PANEL_BACKEND_PORT${BASE_PATH%/}"
  PANEL_URL="https://$DOMAIN:$PANEL_PORT${BASE_PATH%/}"
}

panel_curl() {
  curl --noproxy '*' -sS --connect-timeout 4 --max-time 60 \
    --resolve "$DOMAIN:$PANEL_BACKEND_PORT:127.0.0.1" \
    --resolve "$DOMAIN:$PANEL_PORT:127.0.0.1" "$@"
}

panel_ready() {
  panel_curl -f --max-time 5 "$1/csrf-token" | jq -e '.success and (.obj | type == "string" and length > 0)' >/dev/null
}

wait_panel() {
  local attempt
  for attempt in {1..20}; do
    if panel_ready "$1" 2>/dev/null; then return 0; fi
    sleep 1
  done
  panel_ready "$1"
}

panel_local_only() {
  local listeners
  listeners="$(ss -H -ltnp "sport = :$PANEL_BACKEND_PORT")" || return 1
  [ "$(awk '{print $4}' <<<"$listeners")" = "127.0.0.1:$PANEL_BACKEND_PORT" ] && [[ "$listeners" == *'"x-ui"'* ]]
}
