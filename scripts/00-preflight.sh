#!/usr/bin/env bash
# Стадия 00: проверяем, что сервер подходит, до любых изменений.
. "$(dirname "$0")/lib.sh"

stage "Preflight"
. "$SELF_DIR/panel.sh"
. "$SELF_DIR/nginx.sh"
panel_config

[ "$(id -u)" -eq 0 ] || fail "запускать нужно от root (деплой и так заходит root'ом)"

# --- ОС и архитектура ---
[ -r /etc/os-release ] || fail "нет /etc/os-release — это точно Ubuntu?"
. /etc/os-release
[ "$ID" = "ubuntu" ] || fail "ожидалась Ubuntu, нашли: $ID"
awk -v v="${VERSION_ID:-0}" 'BEGIN{split("20.04",a,".");split(v,b,".");if(b[1]>a[1]||(b[1]==a[1]&&b[2]>=a[2]))exit 0;exit 1}' \
  || fail "Ubuntu ${VERSION_ID:-?} не поддерживается (нужно >= 20.04)"
ok "Ubuntu ${VERSION_ID}"
ARCH="$(uname -m)"
case "$ARCH" in x86_64|aarch64) ok "arch $ARCH" ;; *) fail "arch $ARCH не поддерживается установщиком 3x-ui" ;; esac

# --- Ресурсы ---
[ -c /dev/net/tun ] || fail "для AmneziaWG нужен /dev/net/tun (стадия 76)"
AWG_PORT="${AWG_PORT:-51821}"
case "$AWG_PORT" in
  "${WG_PORT:-51820}"|"${HY2_PORT:-443}") fail "выбери отдельный UDP-порт AWG_PORT для AmneziaWG" ;;
esac
DISK_GB=$(df -BG / | awk 'NR==2{gsub("G","",$4); print $4}')
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
[ "$DISK_GB" -ge 2 ]  || fail "свободно всего ${DISK_GB}G на / (нужно >= 2G)"
[ "$DISK_GB" -ge 5 ]  || warn "свободно ${DISK_GB}G на / — хватит, но впритык"
[ "$MEM_MB" -ge 400 ] || warn "всего ${MEM_MB}M RAM — работать будет, но впритык"
ok "диск ${DISK_GB}G, память ${MEM_MB}M"

# --- Сеть ---
# Проверяем тот же источник, откуда стадия 60 скачает установщик.
curl -4fsS --max-time 10 -o /dev/null https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh \
    || fail "недоступен установщик 3x-ui по HTTPS"
ok "источник установщика доступен"

# Текущая SSH-сессия по IPv6? Тогда отключать IPv6 нельзя, пока не переподключишься по v4
if [ -n "${SSH_CONNECTION:-}" ]; then
  CLI_IP="${SSH_CONNECTION%% *}"
  case "$CLI_IP" in *:*) warn "ты подключён по IPv6 (${CLI_IP}) — после отключения IPv6 сессия умрёт. Переподключись по IPv4." ;; esac
fi

# --- Занятость портов, которые займём (свои x-ui/xray не считаем конфликтом) ---
for p in 80 "${VLESS_PORT:-443}" "$PANEL_PORT" "$PANEL_BACKEND_PORT" "${SUB_PORT}"; do
  [ -z "$p" ] && continue
  line_="$(ss -H -tlnp "sport = :$p" || true)"
  if [ -n "$line_" ]; then
    if [ "$p" = "$PANEL_PORT" ] && [[ "$line_" == *'"nginx"'* ]] &&
       grep -qF "listen $PANEL_PORT ssl;" "$PANEL_CONF" 2>/dev/null; then
      info "порт панели $p обслуживает nginx RouteKit"
    elif [[ "$line_" == *'"x-ui"'* ]] || { [ "$p" = "${VLESS_PORT:-443}" ] && [[ "$line_" == *'"xray'* ]]; }; then
      info "порт $p слушает наша же панель/ядро — ок"
    else
      echo "$line_"
      fail "TCP-порт $p уже занят (см. выше)"
    fi
  fi
done
line_="$(ss -H -ulnp 'sport = :443' || true)"
if [ -n "$line_" ]; then
  if echo "$line_" | grep -qE '"(x-ui|xray)'; then
    info "UDP-порт 443 слушает наше же ядро — ок"
  else
    echo "$line_"
    fail "UDP-порт 443 уже занят"
  fi
fi
# UDP-порт WireGuard (стадия 75) — свободен, или его слушает наш же wg0 именно на этом порту
WG_PORT="${WG_PORT:-51820}"
line_="$(ss -H -ulnp "sport = :${WG_PORT}" 2>/dev/null || true)"
if [ -n "$line_" ]; then
  if systemctl is-active --quiet wg-quick@wg0 2>/dev/null && [ "$(wg show wg0 listen-port 2>/dev/null)" = "$WG_PORT" ]; then
    info "UDP-порт $WG_PORT слушает наш же wg0 — ок"
  else
    echo "$line_"
    fail "UDP-порт $WG_PORT уже занят (нужен для WireGuard — смени WG_PORT в server.env)"
  fi
fi
ok "порты 80/443(+udp)/${PANEL_PORT:-панель}/${SUB_PORT}/${WG_PORT}(udp) проверены"

# --- Домен сайта, Reality и Hysteria2 ---
need_var DOMAIN
need_var SERVER_HOST
resolved="$(getent ahostsv4 "$DOMAIN" | awk 'NR==1{print $1}' || true)"
[ -n "$resolved" ] || fail "нет A-записи для $DOMAIN"
if [[ "$SERVER_HOST" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
  [ "$resolved" = "$SERVER_HOST" ] || fail "A-запись $DOMAIN не совпадает с SERVER_HOST"
else
  # SSH может использовать локальный псевдоним, неизвестный DNS сервера.
  warn "SERVER_HOST не IPv4, проверь соответствие A-записи серверу вручную"
fi
ok "$DOMAIN -> $resolved"

# --- Время (критично для REALITY и ACME) ---
timedatectl set-ntp true 2>/dev/null || true
sync_ok="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)"
[ "$sync_ok" = "yes" ] && ok "время синхронизировано" || warn "NTP-синхронизация: $sync_ok — проверь после этапа обновления"

stage "Preflight пройден"
