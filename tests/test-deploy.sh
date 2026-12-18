#!/usr/bin/env bash
# Локальная Ubuntu-заглушка. Реальные deploy.sh, стадии 05 и 60 и SQLite.
set -euo pipefail
cd "$(dirname "$0")/.."
export LAB="$(mktemp -d)"
trap 'rm -rf "$LAB"' EXIT
mkdir -p "$LAB"/{private/test,bin,mock,scripts,cert/clock.test,x-ui}
cp deploy.sh "$LAB/"
cp bin/lib-profile.sh "$LAB/bin/"
for f in scripts/*.sh; do
  sed -e "s|/etc/x-ui|$LAB/x-ui|g;s|/root/cert|$LAB/cert|g;s|/usr/local/x-ui/x-ui|$LAB/mock/x-ui|g;s|/etc/default/x-ui|$LAB/defaults|g;s|/run/systemd/system|$LAB/systemd|g" "$f" >"$LAB/$f"
done
cd "$LAB"
export PATH="$LAB/mock:$PATH" VPN_SERVER=test
unset ENV_FILE
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=clock.test
DOMAIN=clock.test
PANEL_PORT=31234
BASE_PATH=/abc123/
PANEL_USER=sample
PANEL_PASS=sample
SSH_HARDEN=0
PROFILE
cp private/test/server.env server.env
cat >mock/ssh <<'MOCK'
#!/usr/bin/env bash
echo "${!#}" >>"$LAB/trace"
case "${!#}" in
  'test -e /run/reboot-required') exit 1 ;;
  *'bash scripts/05-'*|*'bash scripts/60-'*) cmd="${!#}"; bash -c "${cmd#*&& }" ;;
esac
MOCK
for cmd in rsync systemctl crontab; do echo '#!/bin/sh' >mock/"$cmd"; done
cat >mock/curl <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *panel/api/*)
    [[ "$*" == *"https://clock.test:2053/abc123/panel/api/"* && "$*" == *"--resolve clock.test:2053:127.0.0.1"* ]] || exit 1
    echo '{"success":true,"obj":[]}' ;;
  *install.sh*)
    cat <<'INSTALL'
set -eu
echo "$XUI_SSL_MODE $XUI_PANEL_PORT" >>"$LAB/installer"
[ ! -e "$LAB/x-ui/x-ui.db" ]
grep -q 'ConditionPathExists=!' "$LAB/systemd/x-ui.service.d/routekit-install.conf"
mkdir -p "$LAB/x-ui"
sqlite3 "$LAB/x-ui/x-ui.db" 'create table settings(key text primary key, value text); create table clients(id text);'
[ ! -f "$LAB/break" ]
INSTALL
    ;;
  *csrf-token*) echo '{"success":true,"obj":"token"}' ;;
  *) echo '{"success":true}' ;;
esac
MOCK
cat >mock/x-ui <<'MOCK'
#!/usr/bin/env bash
echo "$*" >>"$LAB/settings"
echo 'Username and password updated successfully'
MOCK
cat >mock/ss <<'MOCK'
#!/bin/sh
echo 'LISTEN 0 4096 127.0.0.1:2053 0.0.0.0:* users:(("x-ui",pid=1,fd=8))'
MOCK
chmod +x mock/*
openssl req -x509 -newkey rsa:2048 -nodes -days 7 -addext subjectAltName=DNS:clock.test -subj /CN=clock.test -keyout cert/clock.test/privkey.pem -out cert/clock.test/fullchain.pem 2>/dev/null
export SSL_CERT_FILE="$LAB/cert/clock.test/fullchain.pem"
for bad in '60 --fresh' 'all --fresh extra' 'all --frehs' 'all --keep-panel'; do
  if bash deploy.sh $bad >/dev/null 2>&1 || [ -e trace ]; then echo "Принят неверный аргумент $bad"; exit 1; fi
done
bash deploy.sh all >/dev/null
[ ! -e systemd/x-ui.service.d/routekit-install.conf ]
grep -qx 'none 2053' installer
grep -q 'listenIP 127.0.0.1' settings
grep -q 'scripts/65-nginx.sh' trace
db=x-ui/x-ui.db
sqlite3 "$db" "insert into clients values('saved');"
echo 'key' >x-ui/node_token_key.json
bash deploy.sh all >/dev/null
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
[ "$(cat x-ui/node_token_key.json)" = key ]
grep -q 'scripts/05-' trace
touch break
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
[ ! -e systemd/x-ui.service.d/routekit-install.conf ]
rm break
bash deploy.sh all --fresh >/dev/null
[ "$(sqlite3 "$db" 'select count(*) from clients')" = 0 ]
[ ! -e x-ui/node_token_key.json ]
[ "$(find private/test/backups -name '*.tar.gz' | wc -l)" -eq 3 ]
for backup in private/test/backups/*.tar.gz; do
  tar xOzf "$backup" x-ui.db >copy.db
  [ "$(sqlite3 copy.db 'select id from clients')" = saved ]
  [ "$(tar xOzf "$backup" node_token_key.json)" = key ]
done
bash scripts/api.sh GET /panel/api/clients/list | jq -e '.obj == []' >/dev/null
echo 'broken' >"$db"
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(cat "$db")" = broken ]
[ "$(wc -l < installer)" -eq 4 ]
echo 'Чистая установка, сохранение, откат, --fresh и повреждённая БД — OK'
