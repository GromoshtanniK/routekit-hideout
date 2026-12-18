# Общие параметры для стадий 65, 70 и 99. Оба транспорта ведут в один сервер nginx.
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

render_site() {
  local listener
  listener="$(site_listener "$(nginx -v 2>&1)")"
  cat <<CONF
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
}
