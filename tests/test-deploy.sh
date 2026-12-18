#!/usr/bin/env bash
# Локальная Ubuntu-заглушка. Реальные deploy.sh, стадии 05 и 60 и SQLite.
set -euo pipefail
cd "$(dirname "$0")/.."
export LAB="$(mktemp -d)"
trap 'rm -rf "$LAB"' EXIT
mkdir -p "$LAB"/{private/test,bin,mock,scripts,cert/clock.test,etc/x-ui}
cp scripts/index.html "$LAB/private/test/"
cp scripts/awg_params.py "$LAB/scripts/"
cp deploy.sh "$LAB/"
sed "s|^ROOT = Path('/')|ROOT = Path('$LAB')|" scripts/panel_archive.py > "$LAB/scripts/panel_archive.py"
cp bin/{lib-profile,lib-local,tunnel,wg,awg}.sh "$LAB/bin/"
for f in scripts/*.sh; do
  sed -e "s|/dev/net/tun|$LAB/tun|g" -e "s|/etc/os-release|$LAB/os-release|g;s|/proc/meminfo|$LAB/meminfo|g;s|/etc/nginx/conf.d|$LAB/conf.d|g" \
      -e "s|/etc/x-ui|$LAB/etc/x-ui|g;s|/root/cert|$LAB/cert|g;s|/usr/local/x-ui|$LAB/usr/local/x-ui|g;s|/etc/default/x-ui|$LAB/etc/default/x-ui|g;s|/etc/systemd/system|$LAB/etc/systemd/system|g;s|/run/systemd/system|$LAB/systemd|g" "$f" >"$LAB/$f"
done
cd "$LAB"
export PATH="$LAB/mock:$PATH" VPN_SERVER=test
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=clock.test
DOMAIN=clock.test
PANEL_PORT=31234
BASE_PATH=/abc123/
SUB_PORT=31235
SUB_PATH=/subscription/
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
  */wg.py\ export\ *|*/awg.py\ export\ *)
    cmd="${!#}"
    printf '[Interface]\nPrivateKey = %s\n[Peer]\nPublicKey = test\nEndpoint = example.org:1234\n' "${cmd##* }" ;;
  *'bash scripts/05-'*)
    if [ -f "$LAB/partial.tar.gz" ]; then cat "$LAB/partial.tar.gz"; exit 0; fi
    if [ -f "$LAB/truncate" ]; then echo incomplete; exit 0; fi
    cmd="${!#}"; bash -c "${cmd#*&& }" ;;
  *'bash scripts/70-'*) if [ -e "$LAB/break70" ]; then exit 23; fi ;;
  *'bash scripts/60-'*|*'bash scripts/panel-recovery.sh '*) cmd="${!#}"; bash -c "${cmd#*&& }" ;;
esac
MOCK
cat >mock/rsync <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *--exclude=/api.sh*) ;;
  */scripts/index.html) ;;
  */scripts/*) cp "$LAB/scripts/api.sh" "$LAB/active-api" ;;
esac
MOCK
for cmd in systemctl crontab; do echo '#!/bin/sh' >mock/"$cmd"; done
cat >mock/systemctl <<'MOCK'
#!/bin/sh
echo "$*" >>"$LAB/services"
if [ "$*" = 'is-active --quiet nginx' ]; then exit 3; fi
if [ "$*" = 'restart x-ui' ] && [ -f "$LAB/fail-start" ]; then
  rm "$LAB/fail-start"
  exit 1
fi
MOCK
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
[ -z "$XUI_ACME_EMAIL" ] || { echo "Установщик получил email для ACME" >&2; exit 1; }
if [ "$XUI_SSL_MODE" = domain ]; then
  cp "$LAB/fullchain.pem" "$LAB/cert/clock.test/fullchain.pem"
fi
echo "$XUI_SSL_MODE $XUI_PANEL_PORT" >>"$LAB/installer"
[ ! -e "$LAB/etc/x-ui/x-ui.db" ]
grep -q 'ConditionPathExists=!' "$LAB/systemd/x-ui.service.d/routekit-install.conf"
mkdir -p "$LAB/etc/x-ui" "$LAB/usr/local/x-ui/bin" "$LAB/etc/systemd/system/x-ui.service.d" "$LAB/usr/bin"
cp "$LAB/mock/x-ui" "$LAB/usr/local/x-ui/x-ui"
cp "$LAB/mock/x-ui" "$LAB/usr/bin/x-ui"
echo 'unit' >"$LAB/etc/systemd/system/x-ui.service"
echo 'sandbox' >"$LAB/etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf"
case "$(uname -m)" in x86_64) arch=amd64 ;; *) arch=arm64 ;; esac
printf '#!/bin/sh\necho Xray 26.11.9\n' >"$LAB/usr/local/x-ui/bin/xray-linux-$arch"
chmod +x "$LAB/usr/local/x-ui/bin/xray-linux-$arch"
sqlite3 "$LAB/etc/x-ui/x-ui.db" 'create table settings(key text primary key, value text); create table clients(id text); create table users(id integer); create table inbounds(id integer);'
sqlite3 "$LAB/etc/x-ui/x-ui.db" "insert into settings values ('webPort', '2053')"
[ ! -f "$LAB/break" ]
INSTALL
    ;;
  *csrf-token*) echo '{"success":true,"obj":"token"}' ;;
  *) echo '{"success":true}' ;;
esac
MOCK
cat >mock/x-ui <<'MOCK'
#!/usr/bin/env bash
if [ "$1" = -v ]; then echo 3.12.0; exit; fi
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
openssl req -x509 -newkey rsa:2048 -nodes -days 7 -addext subjectAltName=DNS:clock.test -subj /CN=clock.test -keyout cert/clock.test/privkey.pem -out fullchain.pem 2>/dev/null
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
  if bash scripts/00-preflight.sh >preflight.log 2>&1; then exit 1; fi
  grep -q AmneziaWG preflight.log
  ln -s /dev/null tun
  if AWG_PORT=51820 bash scripts/00-preflight.sh >preflight.log 2>&1; then exit 1; fi
  grep -q AWG_PORT preflight.log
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
grep -qx 'domain 2053' installer
grep -q 'listenIP 127.0.0.1' settings
grep -q 'scripts/65-nginx.sh' trace
db=etc/x-ui/x-ui.db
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
tar xOzf wal-backup.tar.gz metadata.json | jq -e '.panel_version == "3.12.0" and .xray_version == "26.11.9"' >/dev/null
tar xOzf wal-backup.tar.gz usr/local/x-ui/x-ui | cmp -s - mock/x-ui
tar xOzf wal-backup.tar.gz etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf | grep -qx sandbox
# До 60 панель остановлена. У копии закрытой базы может не быть -wal и -shm.
rm -f "$db-wal" "$db-shm"
# Даже если в профиле или окружении есть адрес, установщик получает пустую строку.
echo 'ACME_EMAIL=profile@example.org' >>server.env
XUI_ACME_EMAIL=env@example.org bash scripts/60-install-3xui.sh keep present >/dev/null
grep -qx 'none 2053' installer
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
sqlite3 "$db" 'PRAGMA journal_mode=DELETE;' >/dev/null
echo 'key' >etc/x-ui/node_token_key.json
(cd etc/x-ui && sha256sum node_token_key.json > SHA256SUMS && tar czf ../../partial.tar.gz SHA256SUMS x-ui.db node_token_key.json)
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
[ "$(cat etc/x-ui/node_token_key.json)" = key ]
grep -q 'scripts/05-' trace
touch break
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
[ ! -e systemd/x-ui.service.d/routekit-install.conf ]
rm break
bash deploy.sh all --fresh >/dev/null
[ "$(sqlite3 "$db" 'select count(*) from clients')" = 0 ]
[ ! -e etc/x-ui/node_token_key.json ]
[ "$(find private/test/backups -name '*.tar.gz' | wc -l)" -eq 3 ]
for backup in private/test/backups/*.tar.gz; do
  tar xOzf "$backup" x-ui.db >copy.db
  [ "$(sqlite3 copy.db 'select id from clients')" = saved ]
  [ "$(tar xOzf "$backup" node_token_key.json)" = key ]
done
bash scripts/api.sh GET /panel/api/clients/list | jq -e '.obj == []' >/dev/null
bash deploy.sh 60 >/dev/null
[ "$(find private/test/backups -name '*.tar.gz' | wc -l)" -eq 4 ]
# Новая сборка портит схему и не может закончить миграцию.
cp usr/local/x-ui/x-ui original-panel
cp usr/bin/x-ui original-cli
cp usr/local/x-ui/bin/xray-linux-* original-xray
mkdir -p etc/default
echo preserved >etc/default/x-ui
echo custom >etc/systemd/system/x-ui.service
echo dropin >etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf
echo old >usr/local/x-ui/before-upgrade
sqlite3 "$db" "INSERT INTO clients VALUES ('original')"
assert_original() {
  cmp original-panel usr/local/x-ui/x-ui
  cmp original-cli usr/bin/x-ui
  cmp original-xray usr/local/x-ui/bin/xray-linux-*
  grep -qx preserved etc/default/x-ui
  grep -qx custom etc/systemd/system/x-ui.service
  grep -qx dropin etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf
  grep -qx old usr/local/x-ui/before-upgrade
  [ ! -e usr/local/x-ui/bad-release ]
  [ ! -e etc/x-ui.routekit-old ]
  [ ! -e systemd/x-ui.service.d/routekit-install.conf ]
  [ "$(sqlite3 "$db" 'select id from clients')" = original ]
}
cat >mock/x-ui <<'BAD'
#!/usr/bin/env bash
if [ "$1" = migrate ]; then
  touch "$LAB/migration-ran"
  sqlite3 "$LAB/etc/x-ui/x-ui.db" 'DROP TABLE clients'
  echo fail >"$LAB/etc/default/x-ui"
  touch "$LAB/usr/local/x-ui/bad-release"
  for x in "$LAB"/usr/local/x-ui/bin/xray-linux-*; do echo binary >"$x"; done
  exit 42
fi
BAD
if bash deploy.sh all >/dev/null 2>&1; then exit 1; fi
[ -f migration-ran ]
assert_original
cp original-panel mock/x-ui
# Сбой после запуска новой панели на стадии 70 тоже возвращает сборку.
touch break70
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; else [ "$?" = 23 ]; fi
grep -q 'panel-recovery.sh rollback' trace
rm break70
assert_original

# Ручной откат к выбранному полному архиву не запускает установщик.
calls="$(wc -l < installer)"
: >trace
head -c 100 wal-backup.tar.gz >truncated.tar.gz
if bash deploy.sh restore truncated.tar.gz >/dev/null 2>&1 || [ -s trace ]; then exit 1; fi
touch fail-start
if bash deploy.sh restore wal-backup.tar.gz >/dev/null 2>&1; then exit 1; fi
assert_original
bash deploy.sh restore wal-backup.tar.gz >/dev/null
[ "$(sqlite3 "$db" 'select id from clients')" = saved ]
[ ! -e usr/local/x-ui/before-upgrade ]
[ ! -e etc/default/x-ui ]
grep -qx unit etc/systemd/system/x-ui.service
[ "$(wc -l < installer)" -eq "$calls" ]
[ "$(sqlite3 etc/x-ui.before-restore.*/panel/x-ui.db 'select id from clients')" = original ]
echo 'Откат миграции, откат стадии 70, сбой запуска и возврат из архива — OK'
sqlite3 "$db" 'drop table clients'
if bash deploy.sh 05 >/dev/null 2>&1; then echo "Принята неполная база"; exit 1; fi
sqlite3 "$db" 'create table clients(id text)'
: > etc/x-ui/node_token_key.json
if bash deploy.sh 05 >/dev/null 2>&1; then echo "Принят пустой ключ"; exit 1; fi
rm etc/x-ui/node_token_key.json
echo 'broken' >"$db"
if bash deploy.sh all --fresh >/dev/null 2>&1; then exit 1; fi
[ "$(cat "$db")" = broken ]
[ "$(wc -l < installer)" -eq "$calls" ]
echo 'Чистая установка, сохранение, откат, --fresh и повреждённая БД — OK'

# Отдельный запуск стадии и имя клиента из выбранного профиля.
echo 'FIRST_CLIENT_NAME=laptop' >>private/test/server.env
bash deploy.sh 76 >deploy.log
grep -qx 'PrivateKey = laptop' private/test/awg/laptop.conf
if grep -q 'PrivateKey' deploy.log; then exit 1; fi
echo 'Стадия 76 экспортирует конфиг в каталог профиля без вывода ключа — OK'
printf 'WG_CLIENTS=desk laptop\nAWG_CLIENTS=tablet phone\n' >> private/test/server.env
bash deploy.sh 75 >deploy.log
bash deploy.sh 76 >>deploy.log
for conf in wg/desk wg/laptop awg/tablet awg/phone; do
  grep -qx "PrivateKey = ${conf#*/}" "private/test/$conf.conf"
done
test ! -e private/test/wg/phone.conf
test ! -e private/test/awg/desk.conf
if grep -q 'PrivateKey' deploy.log; then exit 1; fi
echo 'Стадии 75 и 76 выгружают все конфиги из отдельных списков — OK'
