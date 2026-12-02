#!/usr/bin/env bash
# Управление клиентами через API панели (запускается на сервере; локально — bin/client.sh).
#
#   clients.sh add <имя> [--gb N] [--days N] [--ips N]   — клиент в оба инбаунда + ссылки
#   clients.sh list                                       — таблица клиентов
#   clients.sh links <имя>                                — ссылки и подписка клиента
#   clients.sh del <имя>                                  — удалить клиента
. "$(dirname "$0")/lib.sh"

API() { bash "$SELF_DIR/api.sh" "$@"; }
DOMAIN_="${DOMAIN:-}"
SUB_PORT="${SUB_PORT:-2096}"

sub_url() { # subId
  local sp
  sp="$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPath';" 2>/dev/null)"
  sp="${sp%/}"
  if [ -n "$DOMAIN_" ] && [ -n "$sp" ]; then
    echo "https://${DOMAIN_}:${SUB_PORT}${sp}/$1"
  fi
  return 0
}

print_links() { # email
  local sub_id links su
  sub_id="$(API GET /panel/api/clients/list | jq -r --arg e "$1" '.obj[]? | select(.email==$e) | .subId')"
  if [ -z "$sub_id" ] || [ "$sub_id" = "null" ]; then
    warn "у клиента '$1' нет subId (или клиент не найден)"
    return 0
  fi
  su="$(sub_url "$sub_id")"
  if [ -n "$su" ]; then info "Подписка: $su"; fi
  # панель не знает свой публичный адрес (nodes пуст) — подставляем домен
  links="$(API GET "/panel/api/clients/subLinks/${sub_id}" | jq -r '.obj[]?' | sed "s|@[^:/?]*:|@${DOMAIN_}:|")"
  if [ -n "$links" ]; then
    printf '%s\n' "$links" | while IFS= read -r l; do info "Линк:   $l"; done
  fi
  return 0
}

inbound_ids() { API GET /panel/api/inbounds/list | jq '[.obj[]? | select(.enable == true) | .id]'; }

cmd_add() {
  local email="$1"; shift || true
  [ -n "$email" ] || fail "использование: clients.sh add <имя> [--gb N] [--days N] [--ips N]"
  local gb=0 days=0 ips=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --gb)   gb="$2";  shift 2 ;;
      --days) days="$2"; shift 2 ;;
      --ips)  ips="$2"; shift 2 ;;
      *) fail "неизвестная опция: $1" ;;
    esac
  done
  if API GET /panel/api/clients/list | jq -e --arg e "$email" '.obj[]? | select(.email==$e)' | grep -q .; then
    fail "клиент '$email' уже существует"
  fi
  local total=0 expiry=0
  if [ "$gb" -gt 0 ]; then total=$(( gb * 1073741824 )); fi
  if [ "$days" -gt 0 ]; then expiry=$(( $(date +%s%3N) + days * 86400000 )); fi
  local ids payload resp
  ids="$(inbound_ids)"
  [ "$ids" != "[]" ] || fail "нет активных инбаундов — сначала стадия 70"
  payload="$(jq -n --arg e "$email" --argjson t "$total" --argjson x "$expiry" \
    --argjson ips "$ips" --argjson ids "$ids" \
    '{client:{email:$e, enable:true, totalGB:$t, expiryTime:$x, limitIp:$ips}, inboundIds:$ids}')"
  resp="$(API POST /panel/api/clients/add "$payload")"
  echo "$resp" | jq -e '.success == true' > /dev/null || fail "не добавился: $resp"
  ok "клиент '$email' добавлен во все активные инбаунды"
  print_links "$email"
}

cmd_list() {
  printf '%-24s %-5s %-9s %-10s %-12s %s\n' email state inbounds traffic expires subId
  API GET /panel/api/clients/list | jq -r '.obj[] | [
    .email,
    (if .enable then "on" else "OFF" end),
    ((.inboundIds | length) | tostring),
    (((.traffic.up + .traffic.down) / 1073741824 * 100 | round / 100 | tostring) + "G"),
    (if .expiryTime == 0 then "-" else (.expiryTime / 1000 | strftime("%Y-%m-%d")) end),
    (.subId // "-")
  ] | @tsv' | column -t -s $'\t'
  return 0
}

cmd_links() { print_links "${1:?имя клиента}"; }

cmd_del() {
  local email="${1:?имя клиента}"
  if API POST "/panel/api/clients/del/${email}?keepTraffic=0" > /dev/null; then
    ok "клиент '$email' удалён"
  else
    fail "не удалось удалить '$email' (он точно есть? см. clients.sh list)"
  fi
}

case "${1:-}" in
  add)  shift; cmd_add "$@" ;;
  list) cmd_list ;;
  links) shift; cmd_links "$@" ;;
  del)  shift; cmd_del "$@" ;;
  *) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
