# Общие параметры для стадий 70 и 99. Каталог доступен nginx и Xray (HTTP/3).
SITE_ROOT=/var/www/routekit
SITE_PORT=18443

site_check() {
  curl --noproxy '*' -fsS --max-time 5 --tlsv1.3 \
    --resolve "${DOMAIN}:$1:127.0.0.1" "https://${DOMAIN}:$1/" |
    cmp -s "$SELF_DIR/index.html" -
}

wait_for_site() {
  local attempt
  for attempt in {1..10}; do
    if site_check "$1" 2>/dev/null; then return 0; fi
    sleep 1
  done
  site_check "$1"
}

install_site() {
  local conf=/etc/nginx/conf.d/routekit.conf default=/etc/nginx/sites-enabled/default
  [[ "$DOMAIN" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] || fail "некорректный DOMAIN"
  [ "$VLESS_PORT" != "$SITE_PORT" ] || fail "порт $SITE_PORT нужен локальному nginx"

  if [ -n "$(ss -H -ltn "sport = :$SITE_PORT")" ] && [ ! -f "$conf" ]; then
    fail "порт $SITE_PORT уже занят, проверь локальные службы"
  fi
  if ! command -v nginx >/dev/null; then
    # nginx-common создаёт default с listen 80, если файла нет при установке.
    # Оставляем порт для standalone ACME, чужой конфиг не перезаписываем.
    mkdir -p /etc/nginx/sites-enabled
    if [ ! -e "$default" ] && [ ! -L "$default" ]; then
      echo '# Порт 80 зарезервирован для ACME.' > "$default"
    fi
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nginx
  fi
  install -d -m 755 "$SITE_ROOT"
  install -m 644 "$SELF_DIR/index.html" "$SITE_ROOT/index.html"
  # В случае ошибки nginx -t сохраняем рабочую конфигурацию на диске.
  local previous
  previous="$(mktemp)"
  if [ -f "$conf" ]; then cp -p "$conf" "$previous"; fi
  cat > "$conf" <<CONF
server {
    listen 127.0.0.1:${SITE_PORT} ssl http2;
    server_name ${DOMAIN};
    ssl_certificate ${CERT};
    ssl_certificate_key ${KEYF};
    ssl_protocols TLSv1.2 TLSv1.3;
    server_tokens off;
    access_log off;
    root ${SITE_ROOT};
    index index.html;
}
CONF
  if ! nginx -t; then
    if [ -s "$previous" ]; then cp -p "$previous" "$conf"; else rm -f "$conf"; fi
    rm -f "$previous"
    fail "nginx отклонил конфигурацию сайта"
  fi
  rm -f "$previous"
  systemctl enable --now nginx
  systemctl reload nginx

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
  systemctl enable routekit-cert.path
  systemctl restart routekit-cert.path
  wait_for_site "$SITE_PORT" || fail "локальный сайт или TLS не прошёл проверку, инбаунды не менялись"
  ok "nginx отдаёт страницу для $DOMAIN через локальный TLS"
}
