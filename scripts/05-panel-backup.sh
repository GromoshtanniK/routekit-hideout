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
  [ ! -e /usr/local/x-ui/x-ui ] && [ ! -e "$dir/node_token_key.json" ] &&
    [ ! -e "$dir/x-ui.db-wal" ] || fail "есть файлы панели без базы"
  echo empty
  exit 0
fi
[ -s "$dir/x-ui.db" ] || fail "пустая база 3x-ui"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
sqlite3 -readonly "$dir/x-ui.db" '.timeout 10000' '.backup x-ui.db'
# .backup включает зафиксированные транзакции из WAL, но сохраняет его режим.
# Переводим только временный снимок в однофайловый формат до расчёта хеша.
journal="$(sqlite3 -bail x-ui.db 'PRAGMA journal_mode=DELETE;')" || fail "не удалось открыть снимок SQLite"
[ "$journal" = delete ] || fail "не удалось отключить WAL на снимке"
check="$(sqlite3 -readonly x-ui.db 'PRAGMA integrity_check;')" || fail "не удалось проверить снимок SQLite"
[ "$check" = ok ] || fail "снимок SQLite не прошёл проверку целостности"
sqlite3 -bail -readonly x-ui.db 'SELECT key, value FROM settings LIMIT 0;
  SELECT id FROM users LIMIT 0;
  SELECT id FROM inbounds LIMIT 0;
  SELECT id FROM clients LIMIT 0;' || fail "неполная база 3x-ui"
if [ -e "$dir/node_token_key.json" ]; then
  [ -s "$dir/node_token_key.json" ] || fail "пустой ключ токенов нод"
  cp "$dir/node_token_key.json" .
fi
if [ -f "$dir/install-result.env" ]; then cp "$dir/install-result.env" .; fi
need_var DOMAIN
python3 "$SELF_DIR/panel_archive.py" pack "$DOMAIN"
