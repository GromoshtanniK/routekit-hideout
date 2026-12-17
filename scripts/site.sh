# Общие параметры для стадий 70 и 99. Оба транспорта ведут в один сервер nginx.
SITE_ROOT=/var/www/routekit
SITE_CONF=/etc/nginx/conf.d/routekit.conf
SITE_REALITY_SOCKET=/run/routekit-reality.sock
SITE_HY2_SOCKET=/run/routekit-hy2.sock

site_check() {
  local args=(--noproxy '*' -fsS --max-time 5)
  case "$1" in
    reality) args+=(--unix-socket "$SITE_REALITY_SOCKET" --tlsv1.3 "https://${DOMAIN}/") ;;
    hy2) args+=(--unix-socket "$SITE_HY2_SOCKET" "http://${DOMAIN}/") ;;
    *) args+=(--tlsv1.3 --resolve "${DOMAIN}:$1:127.0.0.1" "https://${DOMAIN}:$1/") ;;
  esac
  curl "${args[@]}" | cmp -s "$SELF_DIR/index.html" -
}

wait_for_site() {
  local attempt
  for attempt in {1..10}; do
    if site_check "$1" 2>/dev/null; then return 0; fi
    sleep 1
  done
  site_check "$1"
}

# Обычный вывод apt и systemctl оставляем за кадром. При ошибке показываем всё.
site_quiet() {
  local output status
  output="$("$@" 2>&1)" || {
    status=$?
    printf '%s\n' "$output" >&2
    return "$status"
  }
}

# С nginx 1.25.1 HTTP/2 включается отдельной директивой.
site_listener() {
  local major minor patch
  if [[ "$1" =~ nginx/([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
    major="${BASH_REMATCH[1]}"; minor="${BASH_REMATCH[2]}"; patch="${BASH_REMATCH[3]}"
    if (( major > 1 || (major == 1 && (minor > 25 || (minor == 25 && patch >= 1))) )); then
      printf 'listen unix:%s ssl;\n    http2 on;\n' "$SITE_REALITY_SOCKET"
      return
    fi
  fi
  printf 'listen unix:%s ssl http2;\n' "$SITE_REALITY_SOCKET"
}

install_site() (
  # Не зависим от локали, переданной через SSH. Системные настройки не меняем.
  export LC_ALL=C LANG=C
  local conf="$SITE_CONF" default=/etc/nginx/sites-enabled/default
  [[ "$DOMAIN" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] || fail "некорректный DOMAIN"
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
  # В случае ошибки nginx -t сохраняем рабочую конфигурацию на диске.
  local previous listener
  listener="$(site_listener "$(nginx -v 2>&1)")"
  previous="$(mktemp)"
  if [ -f "$conf" ]; then
    cp -p "$conf" "$previous"
    # На время миграции сохраняем действующий адрес до ответа API панели.
    if grep -Eq '^[[:space:]]*listen 127[.]0[.]0[.]1:18443 ssl( http2)?;' "$previous"; then
      listener="${listener}
    listen 127.0.0.1:18443 ssl; # routekit-migration"
    fi
  fi
  cat > "$conf" <<CONF
server {
    ${listener}
    listen unix:${SITE_HY2_SOCKET};
    absolute_redirect off;
    # Xray может сам запросить gzip и распаковать ответ, изменив ETag и длину.
    gzip off;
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
  if ! nginx -tq; then
    if [ -s "$previous" ]; then cp -p "$previous" "$conf"; else rm -f "$conf"; fi
    rm -f "$previous"
    fail "nginx отклонил конфигурацию сайта"
  fi
  rm -f "$previous"
  site_quiet systemctl enable --now nginx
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
  site_quiet systemctl enable routekit-cert.path
  systemctl restart routekit-cert.path
  wait_for_site reality || fail "не прошла проверка TLS сайта через $SITE_REALITY_SOCKET, инбаунды не менялись"
  wait_for_site hy2 || fail "nginx не отдаёт страницу через $SITE_HY2_SOCKET, инбаунды не менялись"
  ok "nginx отдаёт страницу для $DOMAIN через оба Unix-сокета"
)

# Удаляем только временную строку из собственного конфига nginx.
finish_site_migration() {
  if grep -q ' # routekit-migration$' "$SITE_CONF"; then
    sed -i '/ # routekit-migration$/d' "$SITE_CONF"
    nginx -tq
    systemctl reload nginx
  fi
}
