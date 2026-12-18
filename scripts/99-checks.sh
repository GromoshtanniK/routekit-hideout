#!/usr/bin/env bash
# Стадия 99: финальная диагностика всего стека.
. "$(dirname "$0")/lib.sh"

stage "Проверки"

line() { printf '    %-42s %s\n' "$1" "$2"; }

# Система
line "congestion control:" "$(sysctl -n net.ipv4.tcp_congestion_control) (нужно bbr)"
line "qdisc:" "$(sysctl -n net.core.default_qdisc)"
V6="$(ip -6 addr show 2>/dev/null | grep -c 'inet6 .* scope global' || true)"
line "глобальных IPv6:" "$V6 (нужно 0)"
line "время:" "$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo '?')"

# Сервисы
line "x-ui:" "$(systemctl is-active x-ui 2>/dev/null || echo не-активен)"
line "fail2ban:" "$(systemctl is-active fail2ban 2>/dev/null || echo не-активен)"
line "unattended-upgrades:" "$(systemctl is-active unattended-upgrades 2>/dev/null || echo '?')"
fail2ban-client status sshd 2>/dev/null | grep -E 'Currently (banned|failed)' | sed 's/^/    fail2ban sshd: /' || true

# Порты
PANEL_PORT="${PANEL_PORT:-}"
need_var SUB_PORT
VLESS_PORT="${VLESS_PORT:-443}"
HY2_PORT="${HY2_PORT:-443}"
if [ -n "$PANEL_PORT" ]; then
  if ss -H -tlnp "sport = :$PANEL_PORT" | grep -q .; then line "панель (tcp):" "слушает"; else line "панель (tcp):" "НЕ СЛУШАЕТ"; fi
fi
line "vless (tcp):" "$(ss -H -tlnp "sport = :$VLESS_PORT" | grep -q . && echo слушает || echo НЕ СЛУШАЕТ)"
line "hysteria2 (udp):" "$(ss -H -ulnp "sport = :$HY2_PORT" | grep -q . && echo слушает || echo НЕ СЛУШАЕТ)"
line "подписка (tcp):" "$(ss -H -tlnp "sport = :$SUB_PORT" | grep -q . && echo слушает || echo НЕ СЛУШАЕТ)"
WG_PORT="${WG_PORT:-51820}"
if [ -f /etc/wireguard/wg0.conf ]; then
  line "wireguard (udp):" "$(ss -H -uln "sport = :$WG_PORT" | grep -q . && echo слушает || echo НЕ СЛУШАЕТ)"
  line "wireguard unit:" "$(systemctl is-active wg-quick@wg0 2>/dev/null || echo не-активен)"
  line "ip_forward:" "$(sysctl -n net.ipv4.ip_forward) (нужно 1)"
  line "wireguard nat:" "$(iptables -t nat -S POSTROUTING | grep -cE -- '--comment "?vpn-wg"? ') MASQUERADE (нужно 1)"
else
  line "wireguard:" "не установлен (стадия 75)"
fi
if [ -f /etc/routekit-awg/state.json ]; then
  line "amneziawg unit:" "$(systemctl is-active routekit-awg || true)"
  line "amneziawg udp:" "$(/usr/local/lib/routekit-awg/awg show awg0 listen-port || echo НЕ СЛУШАЕТ)"
  line "amneziawg nat:" "$(iptables -t nat -S POSTROUTING | grep -cE -- '--comment "?vpn-awg"? ') MASQUERADE (нужно 1)"
else
  line "amneziawg:" "не установлен (стадия 76)"
fi
if ufw status 2>/dev/null | grep -qE '^80/tcp.*ALLOW'; then
  line "acme (tcp:80):" "открыт в ufw (слушает только при продлении серта)"
else
  line "acme (tcp:80):" "НЕ ОТКРЫТ в ufw — продление сертификата сломается!"
fi

# Прямой вход доступен только на loopback. Публичный проверяем с SNI.
. "$SELF_DIR/panel.sh"
. "$SELF_DIR/nginx.sh"
panel_config
panel_status=0
check_panel() {
  local label="$1"; shift
  if "$@"; then line "$label" OK; else line "$label" ОШИБКА; panel_status=1; fi
}
check_panel "3x-ui только на localhost:" panel_local_only
check_panel "API напрямую:" panel_ready "$BASE"
check_panel "панель через nginx:" panel_ready "$PANEL_URL"
check_panel "спонсоры отключены:" check_sponsors

# Обычный HTTPS-запрос с SNI своего домена должен пройти через Reality.
if [ -n "${DOMAIN:-}" ]; then
  . "$SELF_DIR/site.sh"
  line "nginx (сокет Reality, TLS):" "$(site_check reality && echo OK || echo ОШИБКА)"
  line "nginx (сокет Hysteria2):" "$(site_check hy2 && echo OK || echo ОШИБКА)"
  line "страница через Reality (tcp):" "$(site_check "$VLESS_PORT" && echo OK || echo ОШИБКА)"
  line "перезагрузка сертификата nginx:" "$(systemctl is-active routekit-cert.path || true)"
fi

# Сертификат
if [ -n "${DOMAIN:-}" ] && [ -f "/root/cert/${DOMAIN}/fullchain.pem" ]; then
  EXP="$(openssl x509 -enddate -noout -in "/root/cert/${DOMAIN}/fullchain.pem" 2>/dev/null | cut -d= -f2)"
  DAYS="$(( ( $(date -d "$EXP" +%s) - $(date +%s) ) / 86400 ))"
  line "сертификат ${DOMAIN}:" "истекает через ${DAYS} дн."
fi

# Фаервол
echo
ufw status verbose | sed 's/^/    /'

[ "$panel_status" = 0 ] || fail "панель не прошла проверки"
stage "Диагностика завершена — всё зелёное? Тогда сервер готов."
