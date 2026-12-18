#!/usr/bin/env bash
# Стадия 75: отдельный WireGuard-сервер (wireguard-tools, wg-quick@wg0), вне панели 3x-ui.
# Фаервол для него — в стадии 50 (ufw: порт, форвардинг, NAT). Здесь только туннель:
# пакеты, ключи, конфиги сервера и клиента, форвардинг.
. "$(dirname "$0")/lib.sh"

stage "WireGuard"

WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="${WG_SUBNET:-10.13.13.0/24}"
WG_CLIENT_DNS="${WG_CLIENT_DNS:-8.8.8.8}"
need_var DOMAIN
WG_DIR=/etc/wireguard
WG_IF=wg0
UNIT="wg-quick@${WG_IF}"
WG_NET="${WG_SUBNET%.0/24}"          # 10.13.13.0/24 -> 10.13.13

case "$WG_SUBNET" in
  [1-9]*.*.*.0/24) ;;
  *) fail "WG_SUBNET='$WG_SUBNET' не похож на 10.x.y.0/24 (нужна именно /24)" ;;
esac
read -ra names <<< "${WG_CLIENTS:-$FIRST_CLIENT_NAME}"

export DEBIAN_FRONTEND=noninteractive
apt-get install -y wireguard-tools || fail "не установился wireguard-tools"

# Порт должен быть свободен. Наш wg0 «не в счёт», только если слушает именно этот порт —
# иначе смена WG_PORT на занятый прошла бы молча (ядро позволяет двум wg-интерфейсам делить порт).
if ss -H -uln "sport = :${WG_PORT}" | grep -q .; then
  if ! systemctl is-active --quiet "$UNIT" || [ "$(wg show "$WG_IF" listen-port 2>/dev/null)" != "$WG_PORT" ]; then
    ss -H -ulnp "sport = :${WG_PORT}"
    fail "UDP-порт ${WG_PORT} занят — смени WG_PORT в server.env"
  fi
  info "UDP-порт ${WG_PORT} слушает наш же ${WG_IF}"
fi

# Форвардинг: трафик клиентов уходит наружу через NAT (стадия 50)
printf '# WireGuard: forwarding (routekit-hideout)\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/99-vpn-wireguard.conf
sysctl -q -p /etc/sysctl.d/99-vpn-wireguard.conf || fail "не включился net.ipv4.ip_forward"

install -d -m 700 "$WG_DIR" "$WG_DIR/clients"
result="$(python3 "$SELF_DIR/wg.py" init "$DOMAIN" "$WG_PORT" "$WG_SUBNET" "$WG_CLIENT_DNS" "${names[@]}")"
systemctl enable "$UNIT" > /dev/null 2>&1
if [ "$result" = changed ] || ! systemctl is-active --quiet "$UNIT"; then
  systemctl restart "$UNIT" || { journalctl -u "$UNIT" -n 10 --no-pager; fail "$UNIT не поднялся"; }
  sleep 1
fi

# Проверки
[ "$(wg show "$WG_IF" listen-port 2>/dev/null)" = "$WG_PORT" ] || fail "$WG_IF не слушает порт ${WG_PORT}"
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] || fail "net.ipv4.ip_forward != 1"
ss -H -uln "sport = :${WG_PORT}" | grep -q . || fail "порт ${WG_PORT}/udp не слушается"
ufw status | grep -qE "^${WG_PORT}/udp.*ALLOW" || warn "порт ${WG_PORT}/udp не открыт в ufw — прогони стадию 50"

ok "$WG_IF: $WG_NET.1/24, UDP $WG_PORT, DNS $WG_CLIENT_DNS"
stage "WireGuard готов"
