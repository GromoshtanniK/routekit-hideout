#!/usr/bin/env bash
# Стадия 00: проверяем, что сервер подходит, до любых изменений.
. "$(dirname "$0")/lib.sh"

stage "Preflight"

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
DISK_GB=$(df -BG / | awk 'NR==2{gsub("G","",$4); print $4}')
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
[ "$DISK_GB" -ge 2 ]  || fail "свободно всего ${DISK_GB}G на / (нужно >= 2G)"
[ "$DISK_GB" -ge 5 ]  || warn "свободно ${DISK_GB}G на / — хватит, но впритык"
[ "$MEM_MB" -ge 400 ] || warn "всего ${MEM_MB}M RAM — работать будет, но впритык"
ok "диск ${DISK_GB}G, память ${MEM_MB}M"

# --- Сеть ---
curl -fsS --max-time 10 -o /dev/null https://www.google.com || fail "нет исходящего HTTPS (нужен для установки)"
ok "исходящий доступ в сеть есть"
PUB_IP="$(curl -fsS -4 --max-time 10 https://api.ipify.org || true)"
[ -n "$PUB_IP" ] && ok "публичный IPv4: $PUB_IP" || warn "не удалось определить публичный IPv4"

# Текущая SSH-сессия по IPv6? Тогда отключать IPv6 нельзя, пока не переподключишься по v4
if [ -n "${SSH_CONNECTION:-}" ]; then
  CLI_IP="${SSH_CONNECTION%% *}"
  case "$CLI_IP" in *:*) warn "ты подключён по IPv6 (${CLI_IP}) — после отключения IPv6 сессия умрёт. Переподключись по IPv4." ;; esac
fi

# --- Занятость портов, которые займём (свои x-ui/xray не считаем конфликтом) ---
for p in 80 443 "${PANEL_PORT:-}" "${SUB_PORT:-2096}"; do
  [ -z "$p" ] && continue
  line_="$(ss -H -tlnp "sport = :$p" || true)"
  if [ -n "$line_" ]; then
    if echo "$line_" | grep -qE '"(x-ui|xray)'; then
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
ok "порты 80/443(+udp)/${PANEL_PORT:-панель}/${SUB_PORT:-2096}/${WG_PORT}(udp) проверены"

# --- Домен (если задан) ---
if [ -n "${DOMAIN:-}" ]; then
  need_var ACME_EMAIL
  resolved="$(getent ahostsv4 "$DOMAIN" | awk '{print $1; exit}')"
  [ -n "$resolved" ] || fail "домен $DOMAIN не резолвится (жди DNS / проверь A-запись)"
  if [ -n "$PUB_IP" ] && [ "$resolved" != "$PUB_IP" ]; then
    fail "A-запись $DOMAIN -> $resolved, а IP сервера $PUB_IP. ACME не выпустит сертификат."
  fi
  ok "$DOMAIN -> $resolved"
else
  warn "DOMAIN не задан: без домена Hysteria2 с валидным сертификатом не поднимется (Reality работает и без него)"
fi

# --- Время (критично для REALITY и ACME) ---
timedatectl set-ntp true 2>/dev/null || true
sync_ok="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)"
[ "$sync_ok" = "yes" ] && ok "время синхронизировано" || warn "NTP-синхронизация: $sync_ok — проверь после этапа обновления"

stage "Preflight пройден"
