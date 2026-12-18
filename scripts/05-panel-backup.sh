#!/usr/bin/env bash
# stdout используется как бинарный канал до локального deploy.sh.
. "$(dirname "$0")/lib.sh"
umask 077
dir=/etc/x-ui
if [ -f /etc/default/x-ui ] && grep -Eq '^[[:space:]]*(export +)?XUI_DB_(TYPE|DSN|FOLDER)=' /etc/default/x-ui; then
  fail "проверь /etc/default/x-ui: автоматический бэкап поддерживает только стандартную SQLite"
fi
[ ! -e "$dir.routekit-old" ] || fail "незавершённая установка: проверь $dir.routekit-old"
if [ ! -e "$dir/x-ui.db" ]; then
  [ ! -e "$dir/node_token_key.json" ] && [ ! -e "$dir/x-ui.db-wal" ] || fail "есть данные панели без базы"
  echo empty
  exit 0
fi
[ -s "$dir/x-ui.db" ] || fail "пустая база 3x-ui"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
sqlite3 -readonly "$dir/x-ui.db" '.timeout 10000' '.backup x-ui.db'
[ "$(sqlite3 -readonly x-ui.db 'PRAGMA integrity_check;')" = ok ] || fail "повреждена база панели"
sqlite3 -bail -readonly x-ui.db 'SELECT key, value FROM settings LIMIT 0;
  SELECT id FROM users LIMIT 0;
  SELECT id FROM inbounds LIMIT 0;
  SELECT id FROM clients LIMIT 0;' || fail "неполная база 3x-ui"
files=(x-ui.db)
if [ -e "$dir/node_token_key.json" ]; then
  [ -s "$dir/node_token_key.json" ] || fail "пустой ключ токенов нод"
  cp "$dir/node_token_key.json" .
  files+=(node_token_key.json)
fi
sha256sum "${files[@]}" >SHA256SUMS
tar czf - SHA256SUMS "${files[@]}"
