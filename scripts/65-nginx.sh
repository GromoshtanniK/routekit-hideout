#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"
. "$SELF_DIR/panel.sh"
. "$SELF_DIR/site.sh"
. "$SELF_DIR/nginx.sh"
stage "Сайт и прокси панели"
panel_config
panel_local_only && panel_ready "$BASE" || fail "сначала запусти стадию 60"
export LC_ALL=C LANG=C
default=/etc/nginx/sites-enabled/default
if ! command -v nginx >/dev/null; then
  # nginx-common создаёт default с listen 80, если файла нет при установке.
  # Оставляем порт для standalone ACME, чужой конфиг не перезаписываем.
  mkdir -p /etc/nginx/sites-enabled
  if [ ! -e "$default" ] && [ ! -L "$default" ]; then
    echo '# Порт 80 зарезервирован для ACME.' > "$default"
  fi
  info "установка nginx..."
  apt-get update -qq
  site_quiet env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nginx
fi
install -d -m 755 "$SITE_ROOT"
install -m 644 "$SELF_DIR/index.html" "$SITE_ROOT/index.html"

# В конфиге панели есть закрытый префикс. Подменяем файлы только после рендера.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
render_site > "$tmp/site"
render_panel > "$tmp/panel"
for conf in "$SITE_CONF" "$PANEL_CONF"; do
  if [ -f "$conf" ]; then cp -p "$conf" "$tmp/"; fi
done
rollback_nginx() {
  local conf
  for conf in "$SITE_CONF" "$PANEL_CONF"; do
    if [ -f "$tmp/${conf##*/}" ]; then
      cp -p "$tmp/${conf##*/}" "$conf"
    else
      rm -f "$conf"
    fi
  done
  nginx -tq && systemctl reload nginx || warn "проверь конфигурацию nginx"
  rm -rf "$tmp"
}
trap rollback_nginx EXIT
install -m 644 "$tmp/site" "$SITE_CONF"
install -m 600 "$tmp/panel" "$PANEL_CONF"
nginx -tq
site_quiet systemctl enable --now nginx
systemctl reload nginx
wait_for_site reality || fail "не прошла проверка TLS сайта через $SITE_REALITY_SOCKET"
wait_for_site hy2 || fail "не прошла проверка сайта через $SITE_HY2_SOCKET"
wait_panel "$PANEL_URL" && check_sponsors || fail "проверь HTTPS-прокси панели"
trap - EXIT
rm -rf "$tmp"

# acme.sh обновляет файлы для x-ui. Перечитываем их и в nginx.
cat > /etc/systemd/system/routekit-cert.path <<UNIT
[Path]
PathChanged=$CERT
PathChanged=$KEYF

[Install]
WantedBy=multi-user.target
UNIT
cat > /etc/systemd/system/routekit-cert.service <<'UNIT'
[Service]
Type=oneshot
ExecStart=/usr/sbin/nginx -t
ExecStart=/bin/systemctl reload nginx
UNIT
systemctl daemon-reload
site_quiet systemctl enable routekit-cert.path
systemctl restart routekit-cert.path
ok "Панель без баннеров и сайт на двух Unix-сокетах готовы"
