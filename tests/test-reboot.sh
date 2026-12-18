#!/usr/bin/env bash
# Проверяем оркестратор без сетевых подключений и реальной перезагрузки.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,scripts,private/test}
cp deploy.sh "$tmp/"
cp bin/lib-profile.sh "$tmp/bin/"
cp scripts/10-system-update.sh "$tmp/scripts/"
cd "$tmp"
export PATH="$tmp/bin:$PATH" VPN_SERVER=test
unset ENV_FILE
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=clock.test
SSH_PORT=2222
DOMAIN=clock.test
PANEL_PORT=31234
BASE_PATH=/abc123/
PROFILE

cat >bin/ssh <<'MOCK'
#!/usr/bin/env bash
set -eu
cmd="${!#}"
echo "$cmd" >>trace
old=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
new=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb
case "$cmd" in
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

for stage in 10 10-system-update; do
  run required "$stage"
  assert_ready
  if grep -q 'scripts/20-' trace; then exit 1; fi
done
run disconnect all --fresh
assert_ready
awk '/^ready$/ {up=1} /scripts\/20-/ {if (!up) exit 1; next_stage++} END {if (next_stage!=1) exit 1}' trace
[ "$(grep -c 'scripts/05-' trace)" = 1 ]
[ "$(grep -c 'scripts/10-' trace)" = 1 ]
grep -q '60-install-3xui.sh fresh empty' trace
run none all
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
