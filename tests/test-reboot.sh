#!/usr/bin/env bash
# Проверяем оркестратор без сетевых подключений и реальной перезагрузки.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,scripts,private/test}
cp scripts/index.html "$tmp/private/test/"
cp deploy.sh "$tmp/"
cp bin/{lib-profile,lib-local,tunnel,wg,awg}.sh "$tmp/bin/"
cp scripts/10-system-update.sh scripts/awg_params.py "$tmp/scripts/"
cd "$tmp"
export PATH="$tmp/bin:$PATH" VPN_SERVER=test
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=clock.test
SSH_PORT=2222
DOMAIN=clock.test
PANEL_PORT=31234
PANEL_USER=sample
PANEL_PASS=sample
BASE_PATH=/abc123/
SUB_PORT=31235
SUB_PATH=/subscription/
PROFILE

cat >bin/ssh <<'MOCK'
#!/usr/bin/env bash
set -eu
cmd="${!#}"
echo "$cmd" >>trace
old=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
new=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb
case "$cmd" in
  */wg.py\ export\ *|*/awg.py\ export\ *)
    cmd="${!#}"
    printf '[Interface]\nPrivateKey = %s\n[Peer]\nPublicKey = test\nEndpoint = example.org:1234\n' "${cmd##* }" ;;
  *scripts/05-panel-backup.sh) echo empty ;;
  *scripts/10-system-update.sh) if [ "$scenario" = update_failed ]; then exit 7; fi ;;
  'test -e /run/reboot-required')
    case "$scenario" in none) exit 1 ;; check_failed) exit 255 ;; esac ;;
  'cat /proc/sys/kernel/random/boot_id')
    if [ "$scenario" = invalid ]; then echo unknown; else echo "$old"; fi ;;
  'systemctl --no-block reboot')
    case "$scenario" in refused) exit 1 ;; disconnect) exit 255 ;; esac ;;
  *boot_id*)
    [[ "$*" == *"ControlPath=none"* && "$*" == *"BatchMode=yes"* && "$*" == *"-p 2222"* ]] || exit 99
    echo probe >>probes
    if [ "$scenario" = stale ]; then echo "$old"; exit 0; fi
    case "$(wc -l <probes | tr -d ' ')" in
      1) echo "$old" ;;
      2) exit 255 ;;
      3) exit 1 ;;
      *) echo "$new"; echo ready >>trace ;;
    esac ;;
esac
MOCK
for cmd in sleep rsync; do printf '#!/bin/sh\nexit 0\n' >"bin/$cmd"; done
chmod +x bin/*
run() {
  export scenario="$1"
  shift
  : >trace
  : >probes
  bash deploy.sh "$@" >log 2>&1
}
assert_ready() {
  [ "$(grep -c '^systemctl --no-block reboot$' trace)" = 1 ]
  [ "$(wc -l <probes)" -eq 4 ]
  grep -qx ready trace
}

assert_tunnels() {
  local proto
  for proto in wg awg; do
    grep -qx 'PrivateKey = main' "private/test/$proto/main.conf"
    [ "$(find "private/test/$proto/main.conf" -perm 0600)" = "private/test/$proto/main.conf" ]
    [ "$(find "private/test/$proto" -type d -perm 0700)" = "private/test/$proto" ]
  done
  awk '
    /scripts\/75-wireguard[.]sh/ { wg = NR }
    /\/wg[.]py export main/ { saved_wg = NR }
    /scripts\/76-amneziawg[.]sh/ { awg = NR; count++ }
    /awg[.]py export main/ { saved = NR }
    /scripts\/99-checks[.]sh/ { checks = NR }
    END { exit !(count == 1 && wg > 0 && wg < saved_wg && saved_wg < awg && awg < saved && saved < checks) }
  ' trace || { echo 'Стадия 76 должна запускаться один раз после 75 и до 99' >&2; exit 1; }
}

for stage in 10 10-system-update; do
  run required "$stage"
  assert_ready
  if grep -q 'scripts/20-' trace; then exit 1; fi
done
run disconnect all --fresh
assert_ready
assert_tunnels
awk '/^ready$/ {up=1} /scripts\/20-/ {if (!up) exit 1; next_stage++} END {if (next_stage!=1) exit 1}' trace
[ "$(grep -c 'scripts/05-' trace)" = 1 ]
[ "$(grep -c 'scripts/10-' trace)" = 1 ]
grep -q '60-install-3xui.sh fresh empty' trace
run none all
assert_tunnels
grep -q 'scripts/20-' trace
if grep -q 'systemctl.*reboot' trace; then exit 1; fi
for problem in update_failed check_failed invalid refused stale; do
  if run "$problem" all; then echo "Пропущена ошибка $problem"; exit 1; fi
  if grep -q 'scripts/20-' trace; then exit 1; fi
  case "$problem" in
    update_failed|check_failed|invalid) if grep -q 'systemctl.*reboot' trace; then exit 1; fi ;;
    refused) [ ! -s probes ] ;;
    stale) [ "$(grep -c '^systemctl --no-block reboot$' trace)" = 1 ]; [ -s probes ] ;;
  esac
done
echo 'Стадия 10 отдельно и в all, обрыв SSH, ошибки и таймаут — OK'
