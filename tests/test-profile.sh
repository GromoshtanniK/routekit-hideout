#!/usr/bin/env bash
# Локальные профили, подмена SSH и реальная SQLite без сервера.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp"/{bin,scripts}
cp deploy.sh server.env.example "$tmp/"
cp bin/{lib-profile,generate-config}.sh "$tmp/bin/"
cp scripts/{*.sh,index.html,awg_params.py} "$tmp/scripts/"
cd "$tmp"
export PATH="$tmp/bin:$PATH" VPN_SERVER=first
cat >bin/ssh <<'MOCK'
#!/bin/sh
echo call >>ssh.log
MOCK
cat >bin/rsync <<'MOCK'
#!/usr/bin/env bash
case "${!#}" in
  */scripts/) [[ "$*" == *--exclude=/index.html* ]] ;;
  */scripts/index.html) cp "${@: -2:1}" uploaded.html ;;
  */server.env) cp "${@: -2:1}" server.env ;;
  *) exit 1 ;;
esac
MOCK
chmod +x bin/ssh bin/rsync

# setup ничего не создаёт. Только явный запуск генератора создаёт server.env.
if bash deploy.sh setup first >log 2>&1 || [ -e private ]; then exit 1; fi
if bin/generate-config.sh ../invalid >log 2>&1; then exit 1; fi
for name in first second; do
  bin/generate-config.sh "$name" >setup.log
  file="private/$name/server.env"
  grep -qx SERVER_HOST= "$file"
  grep -qx DOMAIN= "$file"
  grep -Eq '^BASE_PATH=/[a-f0-9]{32}/$' "$file"
  grep -Eq '^SUB_PATH=/[a-f0-9]{32}/$' "$file"
  grep -Eq '^SUB_PORT=[345][0-9]{4}$' "$file"
  [ "$(find "private/$name" -mindepth 1)" = "$file" ]
  [ "$(find "$file" -perm 0600)" = "$file" ]
  [ "$(find "private/$name" -type d -perm 0700)" = "private/$name" ]
  ( . "$file"
    [ "$PANEL_PORT" != "$SUB_PORT" ]
    [ "$BASE_PATH" != "$SUB_PATH" ]
    for secret in "$PANEL_PASS" "$BASE_PATH" "$SUB_PATH"; do
      if grep -Fq "$secret" setup.log; then exit 1; fi
    done
  )
done
file=private/first/server.env
page=private/first/index.html
for key in BASE_PATH SUB_PATH PANEL_USER PANEL_PASS; do
  [ "$(grep "^$key=" "$file")" != "$(grep "^$key=" private/second/server.env)" ]
done
sed -i.bak 's/^SERVER_HOST=$/SERVER_HOST=192.0.2.1/' "$file"
if bash deploy.sh all >log 2>&1 || [ -e ssh.log ]; then exit 1; fi
grep -q DOMAIN log
sed -i.bak 's/^DOMAIN=$/DOMAIN=clock.test/' "$file"
echo '<title>Custom</title>' > "$page"
cp "$file" saved
bin/generate-config.sh first >/dev/null
bash deploy.sh setup >/dev/null
[ ! -e ssh.log ]
cmp -s "$file" saved
printf '\nAWG_JMIN=300\nAWG_JMAX=100\n' >> "$file"
for stage in setup all 76; do
  if bash deploy.sh "$stage" >log 2>&1 || [ -e ssh.log ]; then exit 1; fi
  grep -q AWG_JMIN log
done
cp saved "$file"
printf '\nAWG_I1=<b 0xa123><r 24> # test\n' >> "$file"
bash deploy.sh setup >/dev/null
[ ! -e ssh.log ]
cp saved "$file"
grep -qx '<title>Custom</title>' "$page"
for stage in 65 70 99; do
  rm -f uploaded.html
  bash deploy.sh "$stage" >/dev/null
  cmp -s "$page" uploaded.html
done
rm "$page"
bash deploy.sh 65 >/dev/null
cmp -s scripts/index.html uploaded.html
[ ! -e "$page" ]
rm -f ssh.log
: > "$page"
if bash deploy.sh all >/dev/null 2>&1 || [ -e ssh.log ]; then exit 1; fi
rm "$page"
ln -s server.env "$page"
if bash deploy.sh 65 >/dev/null 2>&1 || [ -e ssh.log ]; then exit 1; fi
rm "$page"
echo 'Генерация профилей, проверка домена, выбор страницы профиля и публичного шаблона — OK'

. scripts/lib.sh
. scripts/panel.sh
. scripts/subscription.sh
panel_config
if (SUB_PATH=; panel_config) 2>/dev/null; then exit 1; fi
if (SUB_PORT=; panel_config) 2>/dev/null; then exit 1; fi
if (SUB_PATH="/bad'/"; panel_config) 2>/dev/null; then exit 1; fi
if (SUB_PORT="$PANEL_PORT"; panel_config) 2>/dev/null; then exit 1; fi
if (SUB_PORT=65536; panel_config) 2>/dev/null; then exit 1; fi
SUB_DB="$tmp/test.db"
sqlite3 "$SUB_DB" "CREATE TABLE settings (id INTEGER PRIMARY KEY, key TEXT, value TEXT);
  INSERT INTO settings (key, value) VALUES ('subPath', '/old/'), ('other', 'keep');"
[ "$(configure_subscription)" = 4 ]
[ "$(configure_subscription)" = 0 ]
[ "$(sqlite3 "$SUB_DB" "SELECT value FROM settings WHERE key='subPort'")" = "$SUB_PORT" ]
[ "$(sqlite3 "$SUB_DB" "SELECT value FROM settings WHERE key='subPath'")" = "$SUB_PATH" ]
[ "$(subscription_url sample)" = "https://clock.test:${SUB_PORT}${SUB_PATH}sample" ]
[ "$(sqlite3 "$SUB_DB" "SELECT value FROM settings WHERE key='other'")" = keep ]
[ "$(sqlite3 "$SUB_DB" "SELECT count(*) FROM settings")" = 5 ]
# Пропущенные и пустые поля остаются в точности как были.
# Значения из окружения не должны подменить настройки профиля.
export SUB_PATH SUB_PORT
for key in SUB_PORT SUB_PATH; do
  for op in delete clear; do
    if [ "$op" = delete ]; then
      sed "/^$key=/d" saved > "$file"
    else
      sed "s|^$key=.*|$key= # пустое поле|" saved > "$file"
    fi
    cp "$file" expected
    bin/generate-config.sh first >/dev/null
    for stage in setup all 50 70; do
      if bash deploy.sh "$stage" >log 2>&1 || [ -e ssh.log ]; then exit 1; fi
      grep -q "$key" log
    done
    cmp -s expected "$file"
    [ ! -e "$page" ]
  done
done
: > "$file"
bin/generate-config.sh first >/dev/null
[ ! -s "$file" ]
if VPN_SERVER= ENV_FILE="$file" bash deploy.sh 50 >log 2>&1 || [ -e ssh.log ]; then exit 1; fi
grep -q VPN_SERVER log
echo 'Существующий файл не изменяется. Путь и порт подписки задаёт server.env — OK'
