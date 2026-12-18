# Снимок остановленной панели и возврат файлов в фиксированные пути на сервере.
dir=/etc/x-ui
old="$dir.routekit-old"
binary=/usr/local/x-ui/x-ui
guard=/run/systemd/system/x-ui.service.d/routekit-install.conf
state=(x-ui.db x-ui.db-wal x-ui.db-shm x-ui.db-journal node_token_key.json install-result.env)

clear_panel() {
  local f
  for f in "${state[@]}"; do rm -f "$dir/$f"; done
}

allow_start() {
  rm -f "$guard"
  systemctl daemon-reload
}

capture_panel() {
  # Никаких изменений в старой установке до завершения копирования.
  install -d -m 700 "$dir"
  mkdir -m 700 "$old"
  if [ -x "$binary" ] || [ -e "$dir/x-ui.db" ]; then
    if ! systemctl stop x-ui; then
      rmdir "$old"
      fail "не удалось остановить x-ui"
    fi
  fi
  if ! python3 "$SELF_DIR/panel_archive.py" capture "$old"; then
    if [ -x "$binary" ]; then systemctl start x-ui || warn 'проверь сервис x-ui'; fi
    rm -rf "$old"
    fail 'не удалось сохранить установленную панель'
  fi
}

wait_restored_panel() {
  local port attempt
  port="$(sqlite3 -readonly "$dir/x-ui.db" "SELECT value FROM settings WHERE key='webPort';")" || return 1
  [[ "$port" =~ ^[0-9]{1,5}$ ]] || return 1
  for attempt in {1..20}; do
    if systemctl is-active --quiet x-ui && ss -H -ltnp "sport = :$port" | grep -q '"x-ui"'; then
      return 0
    fi
    sleep 1
  done
  return 1
}

restore_panel() {
  local src="$1"
  # Пока не проверен запуск прежней версии, сохраняем исходный снимок.
  [ -f "$src/.complete" ] || fail "неполный снимок, проверь $src"
  if [ -x "$binary" ] || [ -e /etc/systemd/system/x-ui.service ]; then
    systemctl stop x-ui
  fi
  python3 "$SELF_DIR/panel_archive.py" apply "$src"
  allow_start
  if systemctl is-active --quiet nginx; then
    nginx -tq
    systemctl reload nginx
  fi
  if [ -x "$binary" ]; then
    systemctl enable x-ui
    systemctl restart x-ui
    wait_restored_panel || fail "x-ui не слушает порт из снимка. Проверь journalctl -u x-ui и $old"
  fi
}

rollback_panel() {
  local code="$1"
  trap - EXIT
  if [ -n "${2:-}" ]; then rm -f "$2"; fi
  warn "Ошибка обновления. Возвращаю сборку и данные из $old"
  restore_panel "$old"
  rm -rf "$old"
  exit "$code"
}
