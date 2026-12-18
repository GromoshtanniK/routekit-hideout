#!/usr/bin/env bash
# Изолированный nginx с тестовым HTTPS backend, без SSH и root.
set -euo pipefail
cd "$(dirname "$0")/.."
SELF_DIR="$PWD/scripts"
fail() { echo "$*" >&2; exit 1; }
need_var() { [ -n "${!1}" ]; }
. scripts/panel.sh
. scripts/site.sh
. scripts/nginx.sh
DOMAIN=clock.test
PANEL_PORT=31234
BASE_PATH=/abc123/
SUB_PORT=31235
SUB_PATH=/subscription/
if (PANEL_BACKEND_PORT=31234; panel_config) 2>/dev/null; then exit 1; fi
if (BASE_PATH='/bad;/'; panel_config) 2>/dev/null; then exit 1; fi
panel_config
[ "$BASE" = https://clock.test:2053/abc123 ]
if ! command -v nginx >/dev/null; then echo 'nginx отсутствует, интеграционный тест пропущен'; exit 0; fi
tmp="$(mktemp -d /tmp/routekit.XXXXXXXX)"
trap 'if [ -f "$tmp/nginx.pid" ]; then kill "$(cat "$tmp/nginx.pid")"; fi; rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir logs
read -r PANEL_PORT PANEL_BACKEND_PORT < <(python3 -c 'import socket
s = [socket.socket(),socket.socket()]
for x in s: x.bind(("127.0.0.1",0))
print(*(x.getsockname()[1] for x in s))')
panel_config
CERT="$tmp/test.pem"
KEYF="$tmp/key.pem"
CA_FILE="$CERT"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -addext subjectAltName=DNS:clock.test \
  -subj /CN=clock.test -keyout "$KEYF" -out "$CERT" 2>/dev/null
export CURL_CA_BUNDLE="$CERT"
SITE_REALITY_SOCKET="$tmp/reality.sock"
SITE_HY2_SOCKET="$tmp/hy2.sock"
SITE_ROOT="$tmp"
cp "$SELF_DIR/index.html" .
cat >nginx.conf <<CONF
pid nginx.pid;
events {}
http {
  server {
    listen 127.0.0.1:$PANEL_BACKEND_PORT ssl;
    ssl_certificate $CERT;
    ssl_certificate_key $KEYF;
    location = /abc123/csrf-token { return 200 '{"success":true,"obj":"token"}'; }
    location / { return 200 '\$request_uri \$http_host \$http_x_forwarded_for \$http_upgrade \$http_connection'; }
  }
CONF
render_site >> nginx.conf
render_panel | sed "s/listen $PANEL_PORT /listen 127.0.0.1:$PANEL_PORT /" >> nginx.conf
echo '}' >> nginx.conf
nginx -p "$tmp/" -c nginx.conf -t
nginx -p "$tmp/" -c nginx.conf
wait_panel "$PANEL_URL"
check_sponsors
[ "$(panel_curl "$PANEL_URL/sponsors?x=1" | jq -c .obj.sponsors)" = '[]' ]
[ "$(panel_curl -o /dev/null -w '%{http_code}' "https://clock.test:$PANEL_PORT/")" = 404 ]
[ "$(panel_curl -H 'X-Forwarded-For: 192.0.2.1' -H 'Upgrade: websocket' "$PANEL_URL/ws?q=ok")" = "/abc123/ws?q=ok clock.test:$PANEL_PORT 127.0.0.1 websocket upgrade" ]
site_check reality
site_check hy2
echo 'nginx, HTTPS, заголовки WebSocket, спонсоры и оба Unix-сокета — OK'
