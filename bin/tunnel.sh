#!/usr/bin/env bash
# Один CLI для WireGuard и AmneziaWG. Ключи выводятся только для conf и qr.
set -euo pipefail
umask 077
usage() {
  echo 'VPN_SERVER=<профиль> bin/tunnel.sh wg|awg list | status | add NAME | remove NAME | save [NAME] | save-defaults | conf [NAME] | qr [NAME]' >&2
  echo 'VPN_SERVER=<профиль> bin/awg.sh init-profiles | preview [NAME]' >&2
  exit 1
}
[ "$#" -ge 2 ] || usage
proto="$1"
action="$2"
shift 2
. "$(dirname "$0")/lib-local.sh"
case "$proto" in
  wg) cmd="python3 $REMOTE_DIR/scripts/wg.py"; unit=wg-quick@wg0 ;;
  awg) cmd="python3 /usr/local/lib/routekit-awg/awg.py"; unit=routekit-awg ;;
  *) usage ;;
esac
dir="$PROFILE_DIR/$proto"

case "$proto/$action" in
  awg/init-profiles)
    [ "$#" = 0 ] || usage
    file="$PROFILE_DIR/awg-profiles.ini"
    if [ -e "$file" ] || [ -L "$file" ]; then
      echo "$file уже существует. Файл оставлен без изменений."
    else
      (set -C; cat "$ROOT/awg-profiles.ini.example" > "$file")
      echo "$file"
    fi
    exit ;;
  awg/preview)
    [ "$#" -le 1 ] || usage
    default_peers awg
    name="${1-${DEFAULT_PEERS[0]}}"
    valid_peer_name "$name" || usage
    exec python3 "$ROOT/scripts/awg_params.py" "$PROFILE_ENV" "$name" ;;
esac

save_peer() (
  local name="$1" tmp
  [ ! -L "$dir" ] || { echo "Каталог $dir не должен быть симлинком" >&2; exit 1; }
  mkdir -p "$dir"
  chmod 700 "$dir"
  tmp="$(mktemp "$dir/.export.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  remote "$cmd export $name" >"$tmp"
  grep -qx '\[Interface\]' "$tmp" && grep -qx '\[Peer\]' "$tmp" &&
    grep -q '^PrivateKey = .' "$tmp" && grep -q '^Endpoint = .' "$tmp" ||
    { echo "Неполный конфиг $proto для $name" >&2; exit 1; }
  mv -f "$tmp" "$dir/$name.conf"
  echo "$dir/$name.conf"
)

case "$action" in
  list|status|save-defaults)
    [ "$#" = 0 ] || usage
    case "$action" in
      list) remote "$cmd list" ;;
      status) remote "systemctl is-active $unit && $cmd status" ;;
      save-defaults)
        default_peers "$proto"
        for name in "${DEFAULT_PEERS[@]}"; do save_peer "$name"; done ;;
    esac
    exit ;;
  add|remove) [ "$#" = 1 ] || usage ;;
  save|conf|qr) [ "$#" -le 1 ] || usage ;;
  *) usage ;;
esac
if [ "$#" = 1 ]; then
  name="$1"
else
  default_peers "$proto"
  name="${DEFAULT_PEERS[0]}"
fi
valid_peer_name "$name" || usage
case "$action" in
  add) remote "$cmd add $name"; save_peer "$name" ;;
  remove) remote "$cmd remove $name" ;;
  save) save_peer "$name" ;;
  conf) remote "$cmd export $name" ;;
  qr)
    command -v qrencode >/dev/null || { echo 'Для QR-кода нужен qrencode' >&2; exit 1; }
    remote "$cmd export $name" | qrencode -t ansiutf8 ;;
esac
