#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib-local.sh"
umask 077
cmd="python3 /usr/local/lib/routekit-awg/awg.py"
usage() { echo "VPN_SERVER=<профиль> bin/awg.sh list | status | add NAME | save NAME | remove NAME" >&2; exit 1; }
action=${1:-}
case "$action" in
  list) remote "$cmd list"; exit ;;
  status) remote "systemctl is-active routekit-awg && $cmd status"; exit ;;
  add|save|remove) [ "$#" = 2 ] || usage ;;
  *) usage ;;
esac
name=$2
export LC_ALL=C
[[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9@._-]{0,62}$ ]] || usage
case "$action" in
  remove) remote "$cmd remove $name"; exit ;;
  add) remote "$cmd add $name" ;;
esac
dir="$PROFILE_DIR/amneziawg"
mkdir -p "$dir"
chmod 700 "$dir"
tmp=$(mktemp "$dir/.export.XXXXXX")
trap 'rm -f "$tmp"' EXIT
remote "$cmd export $name" > "$tmp"
grep -q '^\[Interface\]$' "$tmp"
mv -f "$tmp" "$dir/$name.conf"
echo "$dir/$name.conf"
