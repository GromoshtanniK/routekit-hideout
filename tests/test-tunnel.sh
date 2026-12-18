#!/usr/bin/env bash
# Общий CLI и короткие команды без настоящего SSH.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,private/test}
cp bin/{wg,awg,tunnel,lib-local,lib-profile}.sh "$tmp/bin/"
cd "$tmp"
export VPN_SERVER=test PATH="$tmp/bin:$PATH"
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=example.org
WG_CLIENTS=first laptop
AWG_CLIENTS=second phone
PROFILE
cat >bin/ssh <<'MOCK'
#!/usr/bin/env bash
set -eu
cmd="${!#}"
echo "$cmd" >>trace
case "$cmd" in
  */wg.py\ *) proto=wg ;;
  */awg.py\ *) proto=awg ;;
  *) exit 1 ;;
esac
case "$cmd" in
  *' export '*)
    printf '[Interface]\nPrivateKey = sample\n'
    [ ! -e partial ] || exit 0
    printf '[Peer]\nPublicKey = sample\nEndpoint = %s.example.org:1234\n' "$proto" ;;
  *' add '*|*' remove '*|*' list'|*' status') ;;
  *) exit 1 ;;
esac
MOCK
chmod +x bin/ssh

for proto in wg awg; do
  cli="bin/$proto.sh"
  dir="private/test/$proto"
  bin/tunnel.sh "$proto" add device >log
  if grep -q PrivateKey log; then exit 1; fi
  grep -qx "Endpoint = $proto.example.org:1234" "$dir/device.conf"
  "$cli" save >/dev/null
  "$cli" save-defaults >/dev/null
  "$cli" list
  "$cli" status
  "$cli" conf device | cmp -s - "$dir/device.conf"
  touch partial
  if "$cli" save device >/dev/null 2>&1; then exit 1; fi
  grep -q '^Endpoint' "$dir/device.conf"
  rm partial
  "$cli" remove device
  grep -q "/$proto.py remove device" trace
  : >trace
  for bad in '../test' 'a b' 'a;echo' '.file'; do
    if "$cli" add "$bad" >log 2>&1 || [ -s trace ]; then exit 1; fi
  done
done
for name in wg/first wg/laptop awg/second awg/phone; do
  [ -s "private/test/$name.conf" ]
done
echo 'CLI WG и AWG, имена, списки и сохранение при ошибке экспорта — OK'
