# Единый HTTPS-клиент для стадии 70 и bin/client.sh.
. "$SELF_DIR/panel.sh"
panel_config
need_var PANEL_USER
need_var PANEL_PASS
JAR="$(mktemp)"; chmod 600 "$JAR"; trap 'rm -f "$JAR"' EXIT

# ---------- helpers API ----------
api_login() {
  local resp credentials
  credentials="$(jq -cn --arg u "$PANEL_USER" --arg p "$PANEL_PASS" '{username:$u,password:$p}')"
  # v3.11: CSRF-токен нужен уже на логин — берём заранее (эндпоинт ставит сессионную куку)
  CSRF="$(panel_curl -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"
  resp="$(panel_curl -b "$JAR" -c "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' \
    --data-binary @- "$BASE/login" <<< "$credentials")"
  echo "$resp" | jq -e '.success == true' > /dev/null || fail "логин в панель не удался: $resp"
  CSRF="$(panel_curl -b "$JAR" -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"
  [ -n "$CSRF" ] && [ "$CSRF" != "null" ] || fail "не получили CSRF-токен"
}
api_get()  { panel_curl -b "$JAR" "$BASE$1"; }
api_post() { panel_curl -b "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' --data-binary @- "$BASE$1" <<< "$2"; }
must_ok()  { echo "$2" | jq -e '.success == true' > /dev/null || { fail "API $1: $2"; }; }
