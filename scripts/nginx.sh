PANEL_CONF=/etc/nginx/conf.d/routekit-panel.conf
CA_FILE=/etc/ssl/certs/ca-certificates.crt

render_panel() {
  cat <<CONF
map \$http_upgrade \$routekit_connection {
    default upgrade;
    ''      close;
}
server {
    listen $PANEL_PORT ssl;
    server_name $DOMAIN;
    ssl_certificate $CERT;
    ssl_certificate_key $KEYF;
    ssl_protocols TLSv1.2 TLSv1.3;
    server_tokens off;
    access_log off;
    client_max_body_size 100m;

    location = ${BASE_PATH}sponsors {
        default_type application/json;
        add_header Cache-Control "no-store" always;
        return 200 '{"success":true,"msg":"","obj":{"sponsors":[]}}';
    }
    location ^~ ${BASE_PATH}sponsors/ { return 404; }
    location $BASE_PATH {
        proxy_pass https://127.0.0.1:$PANEL_BACKEND_PORT;
        proxy_ssl_server_name on;
        proxy_ssl_name $DOMAIN;
        proxy_ssl_verify on;
        proxy_ssl_verify_depth 3;
        proxy_ssl_trusted_certificate $CA_FILE;
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Forwarded-Host \$http_host;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$routekit_connection;
        proxy_read_timeout 1h;
    }
    location / { return 404; }
}
CONF
}

check_sponsors() {
  panel_curl -f --max-time 5 "$PANEL_URL/sponsors" |
    jq -e '.success == true and .obj.sponsors == []' >/dev/null &&
    [ "$(panel_curl --max-time 5 -o /dev/null -w '%{http_code}' "$PANEL_URL/sponsors/logo/test.png")" = 404 ]
}
