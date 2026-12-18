#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"
. "$SELF_DIR/panel.sh"
stage "Установка 3x-ui"
panel_config
need_var PANEL_USER
need_var PANEL_PASS
need_var ACME_EMAIL

mode="${1:-}"
snapshot="${2:-}"
dir=/etc/x-ui
old="$dir.routekit-old"
binary=/usr/local/x-ui/x-ui
guard=/run/systemd/system/x-ui.service.d/routekit-install.conf
case "$mode" in keep|fresh) ;; *) fail "запусти через deploy.sh 60 или all" ;; esac
[ ! -e "$old" ] || fail "незавершённая установка: проверь $old"
if [ -e "$dir/x-ui.db" ]; then
  [ "$snapshot" = present ] && [ -s "$dir/x-ui.db" ] || fail "нет подтверждения бэкапа"
else
  [ "$snapshot" = empty ] || fail "после бэкапа пропала база панели"
fi

# Сначала скачиваем установщик. При действующем сертификате не вызываем ACME.
installer="$(mktemp)"
trap 'rm -f "$installer"' EXIT
curl -fsSL --retry 3 https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh >"$installer"
[ -s "$installer" ] && bash -n "$installer" || fail "не удалось получить установщик"
ssl=domain
if [ -s "$KEYF" ] && [ -s "$CERT" ] && openssl x509 -in "$CERT" -noout -checkend 0 >/dev/null &&
   openssl verify -verify_hostname "$DOMAIN" -untrusted "$CERT" "$CERT" >/dev/null 2>&1; then
  ssl=none
fi

# Только файлы панели, сторонние файлы в /etc/x-ui не трогаем.
state=(x-ui.db x-ui.db-wal x-ui.db-shm x-ui.db-journal node_token_key.json install-result.env)
clear_panel() {
  local f
  for f in "${state[@]}"; do rm -f "$dir/$f"; done
}

allow_start() {
  rm -f "$guard"
  systemctl daemon-reload
}

rollback() {
  local status=$?
  trap - EXIT
  rm -f "$installer"
  systemctl stop x-ui || { [ ! -x "$binary" ] || fail "останови x-ui и проверь $old"; }
  clear_panel
  allow_start
  if [ "$snapshot" = present ]; then
    cp -p "$old"/* "$dir/"
    systemctl restart x-ui || warn "проверь сервис x-ui"
  fi
  rm -rf "$old"
  exit "$status"
}

install -d -m 700 "$dir"
mkdir -m 700 "$old"
if [ -x "$binary" ] || [ "$snapshot" = present ]; then systemctl stop x-ui; fi
# После остановки сохраняем последние записи, включая WAL. Оригиналы
# остаются в $old до успешной проверки новой панели.
for f in "${state[@]}"; do
  if [ -e "$dir/$f" ]; then cp -p "$dir/$f" "$old/"; fi
done
trap rollback EXIT
# Установщик вызывает restart до настройки listenIP. Пока существует
# этот drop-in, systemd пропускает запуск даже на чистой установке.
mkdir -p "$(dirname "$guard")"
printf '[Unit]\nConditionPathExists=!%s\n' "$guard" >"$guard"
systemctl daemon-reload
clear_panel
XUI_NONINTERACTIVE=1 XUI_USERNAME="$PANEL_USER" XUI_PASSWORD="$PANEL_PASS" \
XUI_PANEL_PORT="$PANEL_BACKEND_PORT" XUI_WEB_BASE_PATH="$BASE_PATH" \
XUI_ENABLE_FAIL2BAN=true XUI_SSL_MODE="$ssl" XUI_DOMAIN="$DOMAIN" \
XUI_ACME_EMAIL="$ACME_EMAIL" XUI_ACME_HTTP_PORT=80 \
  bash "$installer" </dev/null >/dev/null
systemctl stop x-ui
[ -x "$binary" ] && [ -s "$dir/x-ui.db" ] || fail "не удалось установить 3x-ui"
[ -s "$CERT" ] && [ -s "$KEYF" ] || fail "нет сертификата $DOMAIN, проверь ACME и порт 80"
if [ "$snapshot" = present ] && [ "$mode" = keep ]; then
  clear_panel
  # SQLite может понадобиться создать -wal и -shm в каталоге копии.
  # Не используем immutable, чтобы не потерять последние записи из WAL.
  [ -s "$old/x-ui.db" ] || fail "нет сохранённой базы для восстановления"
  (umask 077; sqlite3 -bail "$old/x-ui.db" ".backup '$dir/x-ui.db'")
  if [ -f "$old/node_token_key.json" ]; then cp -p "$old/node_token_key.json" "$dir/"; fi
  "$binary" migrate
  ok "база панели восстановлена"
fi
chmod 600 "$dir/x-ui.db"
result="$("$binary" setting -username "$PANEL_USER" -password "$PANEL_PASS" \
  -port "$PANEL_BACKEND_PORT" -listenIP 127.0.0.1 -webBasePath "$BASE_PATH")"
[[ "$result" == *'Username and password updated successfully'* ]] || fail "не удалось применить учётные данные"
"$binary" cert -webCert "$CERT" -webCertKey "$KEYF" >/dev/null
allow_start
systemctl restart x-ui
wait_panel "$BASE" && panel_local_only || fail "проверь локальный HTTPS 3x-ui и journalctl -u x-ui"
trap - EXIT
rm -f "$installer"
rm -rf "$old"
if ! x-ui setup-fail2ban >/dev/null 2>&1; then warn "проверь jail 3x-ipl"; fi
stage "3x-ui готов"
