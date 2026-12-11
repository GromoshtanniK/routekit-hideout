#!/usr/bin/env bash
# Стадия 75: отдельный WireGuard-сервер (wireguard-tools, wg-quick@wg0), вне панели 3x-ui.
# Фаервол для него — в стадии 50 (ufw: порт, форвардинг, NAT). Здесь только туннель:
# пакеты, ключи, конфиги сервера и клиента, форвардинг.
. "$(dirname "$0")/lib.sh"

stage "WireGuard"

WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="${WG_SUBNET:-10.13.13.0/24}"
WG_CLIENT_DNS="${WG_CLIENT_DNS:-8.8.8.8}"
PEER="${FIRST_CLIENT_EMAIL:-main}"
need_var DOMAIN
WG_DIR=/etc/wireguard
WG_IF=wg0
UNIT="wg-quick@${WG_IF}"
WG_NET="${WG_SUBNET%.0/24}"          # 10.13.13.0/24 -> 10.13.13

case "$WG_SUBNET" in
  [1-9]*.*.*.0/24) ;;
  *) fail "WG_SUBNET='$WG_SUBNET' не похож на 10.x.y.0/24 (нужна именно /24)" ;;
esac
case "$PEER" in
  ''|*..*|*[!a-zA-Z0-9@._-]*) fail "FIRST_CLIENT_EMAIL='$PEER': имя файла клиента с недопустимыми символами" ;;
esac

# Список клиентов: WG_CLIENTS (через пробел) перекрывает FIRST_CLIENT_EMAIL.
# Адреса выдаются по порядку: первый клиент — .2, второй — .3 и т.д.
PEERS=""
for p in ${WG_CLIENTS:-$PEER}; do
  case "$p" in ''|*..*|*[!a-zA-Z0-9@._-]*) fail "имя клиента '$p' с недопустимыми символами" ;; esac
  case " $PEERS " in *" $p "*) ;; *) PEERS="$PEERS $p" ;; esac
done
PEERS="${PEERS# }"
[ -n "$PEERS" ] || fail "список клиентов пуст (задай FIRST_CLIENT_EMAIL или WG_CLIENTS)"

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

# Ключи генерируются один раз и не меняются при повторных прогонах. umask 077: файлы
# создаются закрытыми сразу (wg ругается на общедоступный файл с ключом).
install -d -m 700 "$WG_DIR" "$WG_DIR/clients"
keygen() { # имя -> $WG_DIR/<имя>.key (600) и <имя>.key.pub; приватный создаётся один раз
  (
    umask 077
    [ -s "$WG_DIR/$1.key" ] || { wg genkey < /dev/null > "$WG_DIR/$1.key.tmp" && mv "$WG_DIR/$1.key.tmp" "$WG_DIR/$1.key"; }
    wg pubkey < "$WG_DIR/$1.key" > "$WG_DIR/$1.key.pub"
  )
}
keygen server
for p in $PEERS; do keygen "client-$p"; done

wg0_conf() {
  cat <<EOF
[Interface]
Address = ${WG_NET}.1/24
ListenPort = ${WG_PORT}
PrivateKey = $(cat "$WG_DIR/server.key")
EOF
  local i=2
  for p in $PEERS; do
    cat <<EOF

[Peer]
# $p
PublicKey = $(cat "$WG_DIR/client-$p.key.pub")
AllowedIPs = ${WG_NET}.${i}/32
EOF
    i=$(( i + 1 ))
  done
}
client_conf() { # имя адрес
  cat <<EOF
[Interface]
PrivateKey = $(cat "$WG_DIR/client-$1.key")
Address = $2/32
DNS = ${WG_CLIENT_DNS}

[Peer]
PublicKey = $(cat "$WG_DIR/server.key.pub")
Endpoint = ${DOMAIN}:${WG_PORT}
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF
}

# Установить файл, если содержимое отличается; вернуть 0, если файл изменён
install_if_changed() { # путь режим
  local tmp; tmp="$(mktemp)"
  cat > "$tmp"
  if cmp -s "$tmp" "$1" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  install -m "$2" "$tmp" "$1"; rm -f "$tmp"; return 0
}

CHANGED=0
wg0_conf | install_if_changed "$WG_DIR/$WG_IF.conf" 600 && CHANGED=1
i=2
for p in $PEERS; do
  client_conf "$p" "${WG_NET}.${i}" | install_if_changed "$WG_DIR/clients/${p}.conf" 600 && CHANGED=1
  i=$(( i + 1 ))
done

systemctl enable "$UNIT" > /dev/null 2>&1
if [ "$CHANGED" = 1 ] || ! systemctl is-active --quiet "$UNIT"; then
  systemctl restart "$UNIT" || { journalctl -u "$UNIT" -n 10 --no-pager; fail "$UNIT не поднялся"; }
  sleep 1
fi

# Проверки
[ "$(wg show "$WG_IF" listen-port 2>/dev/null)" = "$WG_PORT" ] || fail "$WG_IF не слушает порт ${WG_PORT}"
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] || fail "net.ipv4.ip_forward != 1"
ss -H -uln "sport = :${WG_PORT}" | grep -q . || fail "порт ${WG_PORT}/udp не слушается"
ufw status | grep -qE "^${WG_PORT}/udp.*ALLOW" || warn "порт ${WG_PORT}/udp не открыт в ufw — прогони стадию 50"

ok "${WG_IF}: ${WG_NET}.1:${WG_PORT}/udp, клиенты: $(for p in $PEERS; do printf '%s ' "$p"; done)(адреса с ${WG_NET}.2), весь трафик (0.0.0.0/0), DNS ${WG_CLIENT_DNS}"
info "Конфиг клиента: /etc/wireguard/clients/${PEER}.conf на сервере; локально — bin/wg.sh (save | qr)"

stage "WireGuard готов"
