#!/usr/bin/env bash
# WireGuard-клиент стадии 75. Сервер выбирается через VPN_SERVER.
#
#   bin/wg.sh                 — клиентский конфиг в stdout
#   bin/wg.sh save            — сохранить в ./private/<сервер>/wireguard/<клиент>.conf
#   bin/wg.sh qr              — QR-код конфига в терминал (нужен qrencode)
#   bin/wg.sh status          — состояние wg0 на сервере (без ключей)
#
#   VPN_SERVER=my-vps bin/wg.sh save
. "$(dirname "$0")/lib-local.sh"

PEER="${FIRST_CLIENT_EMAIL:-main}"
check_name "$PEER"
CONF_DIR="$PROFILE_DIR/wireguard"
OUT="$CONF_DIR/${PEER}.conf"

client_conf() { remote "cat /etc/wireguard/clients/${PEER}.conf"; }

case "${1:-conf}" in
  conf|save)
    remote "test -f /etc/wireguard/clients/${PEER}.conf" 2>/dev/null \
      || { echo "на сервере нет /etc/wireguard/clients/${PEER}.conf — прогони стадию 75" >&2; exit 1; }
    conf="$(client_conf)" || exit 1
    [ -n "$conf" ] || { echo "не получили конфиг с сервера" >&2; exit 1; }
    if [ "${1:-conf}" = "save" ]; then
      umask 077
      mkdir -p "$CONF_DIR" && chmod 700 "$ROOT/private" "$PROFILE_DIR" "$CONF_DIR" || exit 1
      tmp="$(mktemp "${OUT}.XXXXXX")" || exit 1
      trap 'rm -f "$tmp"' EXIT
      printf '%s\n' "$conf" > "$tmp" && mv -f "$tmp" "$OUT" || exit 1
      echo "Готово: $OUT (внутри приватный ключ клиента)"
    else
      printf '%s\n' "$conf"
    fi ;;
  qr)
    command -v qrencode > /dev/null || { echo "нет qrencode: brew install qrencode" >&2; exit 1; }
    client_conf | qrencode -t ansiutf8 ;;
  status)
    remote "wg show wg0 | grep -vE 'private key'; echo '--- unit:'; systemctl is-active wg-quick@wg0; echo '--- ufw:'; ufw status | grep -iE 'wireguard|${WG_PORT:-51820}'" ;;
  *)
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
