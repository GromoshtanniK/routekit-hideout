#!/usr/bin/env bash
# Стадия 70: инбаунды VLESS+Reality (TCP) и Hysteria2 (UDP) через API панели,
# первый клиент в обоих инбаундах, TLS для подписки.
. "$(dirname "$0")/lib.sh"

stage "Инбаунды и первый клиент"

need_var PANEL_PORT; need_var PANEL_USER; need_var PANEL_PASS; need_var BASE_PATH
need_var DOMAIN; need_var ACME_EMAIL          # hy2 без валидного сертификата не поднимаем
VLESS_PORT="${VLESS_PORT:-443}"
HY2_PORT="${HY2_PORT:-443}"
SUB_PORT="${SUB_PORT:-2096}"
. "$SELF_DIR/site.sh"
CERT="/root/cert/${DOMAIN}/fullchain.pem"
KEYF="/root/cert/${DOMAIN}/privkey.pem"
[ -f "$CERT" ] && [ -f "$KEYF" ] || fail "нет сертификата $CERT — сначала стадия 60"

# Схема панели: https, если установщику был задан домен (SSL включается автоматически)
BASE_PATH_NOSLASH="${BASE_PATH%/}"
PANEL_SCHEME="http"
if curl -sk -o /dev/null --max-time 3 "https://127.0.0.1:${PANEL_PORT}${BASE_PATH_NOSLASH}/"; then
  PANEL_SCHEME="https"
fi
BASE="${PANEL_SCHEME}://127.0.0.1:${PANEL_PORT}${BASE_PATH_NOSLASH}"
JAR="$(mktemp)"; chmod 600 "$JAR"; trap 'rm -f "$JAR"' EXIT

# ---------- helpers API ----------
api_login() {
  local resp
  # v3.11: CSRF-токен нужен уже на логин — берём заранее (эндпоинт ставит сессионную куку)
  CSRF="$(curl -sk -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"
  resp="$(curl -sk -b "$JAR" -c "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' \
    -d "{\"username\":\"${PANEL_USER}\",\"password\":\"${PANEL_PASS}\"}" "$BASE/login")"
  echo "$resp" | jq -e '.success == true' > /dev/null || fail "логин в панель не удался: $resp"
  CSRF="$(curl -sk -b "$JAR" -c "$JAR" "$BASE/csrf-token" | jq -r '.obj')"
  [ -n "$CSRF" ] && [ "$CSRF" != "null" ] || fail "не получили CSRF-токен"
}
api_get()  { curl -sk -b "$JAR" "$BASE$1"; }
api_post() { curl -sk -b "$JAR" -H "X-CSRF-Token: $CSRF" -H 'Content-Type: application/json' --data-binary @- "$BASE$1" <<< "$2"; }
must_ok()  { echo "$2" | jq -e '.success == true' > /dev/null || { fail "API $1: $2"; }; }

api_login

# ---------- существующие инбаунды ----------
INBOUNDS="$(api_get '/panel/api/inbounds/list')"
must_ok 'inbounds/list' "$INBOUNDS"
existing() {
  jq -r --arg r "$1" '
    [.obj[] | select(.remark==$r)] |
    if length > 1 then error("несколько инбаундов " + $r) else .[0].id // empty end
  ' <<< "$INBOUNDS"
}
VLESS_ID="$(existing vless-reality)"
HY2_ID="$(existing hysteria2)"

with_site() {
  jq -ec --arg domain "$DOMAIN" --arg dest "$SITE_REALITY_SOCKET" --arg upstream "unix://$SITE_HY2_SOCKET" \
    --argjson vless "$VLESS_PORT" --argjson hy2 "$HY2_PORT" -f "$SELF_DIR/site-inbound.jq"
}

# Сверяем полную конфигурацию, не пересоздаём клиентов и ключи.
site_update() {
  local id="$1" before after resp
  before="$(api_get "/panel/api/inbounds/get/$id" | jq -ec 'select(.success) | .obj | del(.clientStats)')"
  after="$(with_site <<< "$before")"
  if [ "$before" != "$after" ]; then
    resp="$(api_post "/panel/api/inbounds/update/$id" "$after")"
    must_ok "inbounds/update/$id" "$resp"
    ok "настройки сайта обновлены (id=$id)"
  else
    ok "сайт уже настроен (id=$id)"
  fi
}

# Проверяем обе схемы до первого изменения в панели.
for id in "$VLESS_ID" "$HY2_ID"; do
  [ -n "$id" ] || continue
  jq -e --argjson id "$id" '.obj[] | select(.id==$id)' <<< "$INBOUNDS" | with_site >/dev/null
done
install_site

# ---------- VLESS + REALITY (TCP) ----------
if [ -n "$VLESS_ID" ]; then
  site_update "$VLESS_ID"
else
  XRAY="$(ls /usr/local/x-ui/bin/xray-linux-* 2>/dev/null | head -n1)"
  [ -n "$XRAY" ] || fail "не нашёлся бинарник xray в /usr/local/x-ui/bin/"
  KEYS_OUT="$("$XRAY" x25519)"
  # формат вывода xray: "PrivateKey: ..." и "Password (PublicKey): ..." (в старых версиях "Private key:")
  PRIV_KEY="$(printf '%s\n' "$KEYS_OUT" | awk -F': *' '/PrivateKey:/{print $2}')"
  PUB_KEY="$(printf '%s\n'  "$KEYS_OUT" | awk -F': *' '/PublicKey/{print $2}')"
  SHORT_ID="$(openssl rand -hex 8)"
  [ -n "$PRIV_KEY" ] && [ -n "$PUB_KEY" ] || fail "не смогли сгенерировать x25519-ключи"
  PAYLOAD="$(jq -n --arg priv "$PRIV_KEY" \
    --arg pub "$PUB_KEY" --arg sid "$SHORT_ID" --argjson port "$VLESS_PORT" '
    {up:0, down:0, total:0, remark:"vless-reality", enable:true, expiryTime:0,
     listen:"", port:$port, protocol:"vless",
     settings:{clients:[], decryption:"none"},
     streamSettings:{network:"tcp", security:"reality",
       realitySettings:{show:false,
         privateKey:$priv, shortIds:[$sid],
         settings:{publicKey:$pub, fingerprint:"chrome", spiderX:"/"}}},
     sniffing:{enabled:true, destOverride:["http","tls","quic"]}}' | with_site)"
  RESP="$(api_post '/panel/api/inbounds/add' "$PAYLOAD")"
  must_ok 'inbounds/add (vless)' "$RESP"
  VLESS_ID="$(echo "$RESP" | jq -r '.obj.id')"
  ok "vless-reality создан (id=$VLESS_ID, порт ${VLESS_PORT}/tcp)"
fi

finish_site_migration

# ---------- Hysteria2 (UDP + TLS, транспорт hysteria v2) ----------
if [ -n "$HY2_ID" ]; then
  site_update "$HY2_ID"
else
  HY2_PAYLOAD="$(jq -n --argjson port "$HY2_PORT" --arg cert "$CERT" --arg keyf "$KEYF" \
    --arg auth "$(openssl rand -base64 18 | tr -d '/+=')" '
    {up:0, down:0, total:0, remark:"hysteria2", enable:true, expiryTime:0,
     listen:"", port:$port, protocol:"hysteria",
     settings:{version:2},
     streamSettings:{network:"hysteria", security:"tls",
       hysteriaSettings:{version:2, auth:$auth, udpIdleTimeout:60},
       tlsSettings:{certificates:[{certificateFile:$cert, keyFile:$keyf}]}},
     sniffing:{enabled:false}}' | with_site)"
  RESP="$(api_post '/panel/api/inbounds/add' "$HY2_PAYLOAD")"
  must_ok 'inbounds/add (hysteria2)' "$RESP"
  HY2_ID="$(echo "$RESP" | jq -r '.obj.id')"
  ok "hysteria2 создан (id=$HY2_ID, порт ${HY2_PORT}/udp)"
fi

# ---------- первый клиент (сразу в обоих инбаундах, секреты генерирует панель) ----------
if ! api_get '/panel/api/clients/list' | jq -e --arg e "$FIRST_CLIENT_EMAIL" '.obj[]? | select(.email==$e)' | grep -q .; then
  RESP="$(api_post '/panel/api/clients/add' "$(jq -n --arg e "$FIRST_CLIENT_EMAIL" \
    --argjson v "$VLESS_ID" --argjson h "$HY2_ID" \
    '{client:{email:$e, enable:true, flow:"xtls-rprx-vision"}, inboundIds:[$v,$h]}')")"
  if ! echo "$RESP" | jq -e '.success == true' > /dev/null; then
    # без flow (на случай строгой валидации для hy2)
    RESP="$(api_post '/panel/api/clients/add' "$(jq -n --arg e "$FIRST_CLIENT_EMAIL" \
      --argjson v "$VLESS_ID" --argjson h "$HY2_ID" \
      '{client:{email:$e, enable:true}, inboundIds:[$v,$h]}')")"
  fi
  must_ok 'clients/add' "$RESP"
  ok "клиент '$FIRST_CLIENT_EMAIL' добавлен в оба инбаунда"
else
  ok "клиент '$FIRST_CLIENT_EMAIL' уже есть"
fi

# ---------- TLS и порт для подписки ----------
# Установщик уже прописывает subCertFile/subKeyFile; сверяем и дополняем при расхождении
set_sub_setting() { # key value
  if sqlite3 /etc/x-ui/x-ui.db "UPDATE settings SET value='$2' WHERE key='$1';" 2>/dev/null; then
    info "sub: $1 = $2"
  fi
}
SUB_CHANGED=0
if sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPath';" 2>/dev/null | grep -q /; then
  CUR_CERT="$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subCertFile';")"
  if [ "$CUR_CERT" != "$CERT" ]; then
    set_sub_setting subCertFile "$CERT"; set_sub_setting subKeyFile "$KEYF"; SUB_CHANGED=1
  fi
  CUR_SUB_PORT="$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPort';")"
  if [ -n "$CUR_SUB_PORT" ] && [ "$CUR_SUB_PORT" != "$SUB_PORT" ]; then
    set_sub_setting subPort "$SUB_PORT"; SUB_CHANGED=1
  fi
else
  warn "не нашли настройки подписки в БД — проверь их в панели (Настройки -> Subscription)"
fi
if [ "$SUB_CHANGED" = 1 ]; then
  systemctl restart x-ui && sleep 3 && api_login
fi

# Применение настроек Xray после запроса к панели может быть асинхронным.
if ! wait_for_site "$VLESS_PORT"; then
  if [ -z "$(ss -H -ltn "sport = :$VLESS_PORT")" ]; then
    fail "TCP $VLESS_PORT никто не слушает. Проверь vless-reality в 3x-ui и журнал x-ui."
  fi
  fail "TCP $VLESS_PORT занят, но проверка HTTPS через 127.0.0.1 не прошла. Проверь адрес прослушивания, сертификат и содержимое страницы."
fi
ok "страница https://${DOMAIN}:${VLESS_PORT}/ доступна через Reality"

# ---------- выдача ----------
SUB_ID="$(api_get '/panel/api/clients/list' | jq -r --arg e "$FIRST_CLIENT_EMAIL" '.obj[]? | select(.email==$e) | .subId')"
echo
stage "Готово. Подключение клиентов"
info "Панель:        ${PANEL_SCHEME}://${DOMAIN}:${PANEL_PORT}${BASE_PATH}"
if [ -n "$SUB_ID" ] && [ "$SUB_ID" != "null" ]; then
  SUB_PATH="$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPath';" 2>/dev/null)"
  SUB_PATH="${SUB_PATH%/}"
  if [ -n "$SUB_PATH" ]; then
    info "Подписка:      https://${DOMAIN}:${SUB_PORT}${SUB_PATH}/${SUB_ID}"
  fi
  # панель не знает свой публичный адрес (nodes пуст) — подставляем домен в хост линков
  LINKS="$(api_get "/panel/api/clients/subLinks/${SUB_ID}" | jq -r '.obj[]?' | sed "s|@[^:/?]*:|@${DOMAIN}:|")"
  if [ -n "$LINKS" ]; then
    printf '%s\n' "$LINKS" | while IFS= read -r l; do info "Линк: $l"; done
  fi
else
  warn "subId не получен — ссылки смотри в панели (Inbounds -> клиенты)"
fi
info "Reality SNI:   ${DOMAIN}"
info "Новые клиенты: bin/client.sh add <имя>"
