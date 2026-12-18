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
  sed -e "s|/etc/os-release|$LAB/os-release|g;s|/proc/meminfo|$LAB/meminfo|g;s|/etc/nginx/conf.d|$LAB/conf.d|g" \
      -e "s|/etc/x-ui|$LAB/x-ui|g;s|/root/cert|$LAB/cert|g;s|/usr/local/x-ui/x-ui|$LAB/mock/x-ui|g;s|/etc/default/x-ui|$LAB/defaults|g;s|/run/systemd/system|$LAB/systemd|g" "$f" >"$LAB/$f"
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
  *'bash scripts/05-'*)
    if [ -f "$LAB/partial.tar.gz" ]; then cat "$LAB/partial.tar.gz"; exit 0; fi
    if [ -f "$LAB/truncate" ]; then echo incomplete; exit 0; fi
    cmd="${!#}"; bash -c "${cmd#*&& }" ;;
  *'bash scripts/60-'*) cmd="${!#}"; bash -c "${cmd#*&& }" ;;
esac
MOCK
cat >mock/rsync <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *--exclude=/api.sh*) ;;
  */scripts/*) cp "$LAB/scripts/api.sh" "$LAB/active-api" ;;
esac
MOCK
for cmd in systemctl crontab; do echo '#!/bin/sh' >mock/"$cmd"; done
cat >mock/curl <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *panel/api/*)
    [[ "$*" == *"https://clock.test:2053/abc123/panel/api/"* && "$*" == *"--resolve clock.test:2053:127.0.0.1"* ]] || exit 1
    echo '{"success":true,"obj":[]}' ;;
  *-o\ /dev/null*) exit 0 ;;
  *install.sh*)
    cat <<'INSTALL'
set -eu
echo "$XUI_SSL_MODE $XUI_PANEL_PORT" >>"$LAB/installer"
[ ! -e "$LAB/x-ui/x-ui.db" ]
grep -q 'ConditionPathExists=!' "$LAB/systemd/x-ui.service.d/routekit-install.conf"
mkdir -p "$LAB/x-ui"
sqlite3 "$LAB/x-ui/x-ui.db" 'create table settings(key text primary key, value text); create table clients(id text); create table users(id integer); create table inbounds(id integer);'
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
case "$*" in
  *:2053) echo 'LISTEN 0 4096 127.0.0.1:2053 0.0.0.0:* users:(("x-ui",pid=1,fd=8))' ;;
  *:31234) echo 'LISTEN 0 511 0.0.0.0:31234 0.0.0.0:* users:(("nginx",pid=2,fd=3))' ;;
esac
MOCK
chmod +x mock/*
openssl req -x509 -newkey rsa:2048 -nodes -days 7 -addext subjectAltName=DNS:clock.test -subj /CN=clock.test -keyout cert/clock.test/privkey.pem -out cert/clock.test/fullchain.pem 2>/dev/null
export SSL_CERT_FILE="$LAB/cert/clock.test/fullchain.pem"
for bad in '60--fresh' '60-install' '60 --fresh' 'all --fresh extra' 'all --frehs' 'all --keep-panel'; do
  if bash deploy.sh $bad >/dev/null 2>&1 || [ -e trace ]; then echo "Принят неверный аргумент $bad"; exit 1; fi
done
# Занятый порт nginx принимается только при совпадении с нашим конфигом.
(
  mkdir conf.d
  echo 'MemTotal: 1048576 kB' >meminfo
  printf 'ID=ubuntu\nVERSION_ID=24.04\n' >os-release
  id() { echo 0; }
  uname() { echo x86_64; }
  df() { printf 'header\nroot 12G 1G 11G\n'; }
  timedatectl() { echo yes; }
  getent() { echo 192.0.2.1; }
  export -f id uname df timedatectl getent
  if bash scripts/00-preflight.sh >/dev/null 2>&1; then exit 1; fi
  echo '    listen 31234 ssl;' >conf.d/routekit-panel.conf
  bash scripts/00-preflight.sh >/dev/null
)
echo previous >active-api
bash deploy.sh 05-panel-backup >/dev/null
grep -qx previous active-api || { echo "Бэкап заменил активный API"; exit 1; }
bash deploy.sh all >/dev/null
cmp -s active-api scripts/api.sh
[ ! -e systemd/x-ui.service.d/routekit-install.conf ]
grep -qx 'none 2053' installer
grep -q 'listenIP 127.0.0.1' settings
grep -q 'scripts/65-nginx.sh' trace
db=x-ui/x-ui.db
# Открытая панель держит последнюю транзакцию в WAL. В архиве нужен
# автономный снимок, который macOS sqlite3 сможет проверить с -readonly.
python3 - "$db" <<'PYTHON'
import sqlite3, subprocess, sys
db = sqlite3.connect(sys.argv[1])
assert db.execute("PRAGMA journal_mode=WAL").fetchone()[0] == "wal"
db.execute("INSERT INTO clients VALUES ('saved')")
db.commit()
subprocess.run(["bash", "deploy.sh", "05"], check=True, stdout=subprocess.DEVNULL)
assert db.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
db.close()
PYTHON
tar xOzf private/test/backups/*.tar.gz x-ui.db > snapshot.db
[ "$(sqlite3 -readonly snapshot.db 'PRAGMA journal_mode; PRAGMA integrity_check; SELECT id FROM clients;')" = $'delete\nok\nsaved' ]
mv private/test/backups/*.tar.gz wal-backup.tar.gz
# До 60 панель остановлена. У копии закрытой базы может не быть -wal и -shm.
rm -f "$db-wal" "$db-shm"
bash scripts/60-install-3xui.sh keep present >/dev/null
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
sqlite3 "$db" 'PRAGMA journal_mode=DELETE;' >/dev/null
echo 'key' >x-ui/node_token_key.json
(cd x-ui && sha256sum node_token_key.json > SHA256SUMS && tar czf ../partial.tar.gz SHA256SUMS x-ui.db node_token_key.json)
for flag in '' '--fresh'; do
  if bash deploy.sh all $flag >/dev/null 2>&1; then echo "Принят архив без хеша базы"; exit 1; fi
done
rm partial.tar.gz
touch truncate
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(wc -l < installer)" -eq 2 ]
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
rm truncate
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
bash deploy.sh 60 >/dev/null
[ "$(find private/test/backups -name '*.tar.gz' | wc -l)" -eq 4 ]
sqlite3 "$db" 'drop table clients'
if bash deploy.sh 05 >/dev/null 2>&1; then echo "Принята неполная база"; exit 1; fi
sqlite3 "$db" 'create table clients(id text)'
: > x-ui/node_token_key.json
if bash deploy.sh 05 >/dev/null 2>&1; then echo "Принят пустой ключ"; exit 1; fi
rm x-ui/node_token_key.json
echo 'broken' >"$db"
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(cat "$db")" = broken ]
[ "$(wc -l < installer)" -eq 6 ]
echo 'Чистая установка, сохранение, откат, --fresh и повреждённая БД — OK'
