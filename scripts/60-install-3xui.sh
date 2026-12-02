#!/usr/bin/env bash
# Стадия 60: установка 3x-ui официальным скриптом (non-interactive),
# приведение настроек панели к server.env, SSL-сертификат домена, fail2ban-интеграция панели.
. "$(dirname "$0")/lib.sh"

stage "Установка 3x-ui"

need_var PANEL_PORT
need_var PANEL_USER
need_var PANEL_PASS
need_var BASE_PATH

# --- Non-interactive установка официальным скриптом (пропуск, если уже стоит) ---
if command -v x-ui > /dev/null 2>&1; then
  info "3x-ui уже установлен — переустановку пропускаю"
else
  export XUI_NONINTERACTIVE=1
  export XUI_USERNAME="$PANEL_USER"
  export XUI_PASSWORD="$PANEL_PASS"
  export XUI_PANEL_PORT="$PANEL_PORT"
  export XUI_WEB_BASE_PATH="$BASE_PATH"
  export XUI_ENABLE_FAIL2BAN=true
  if [ -n "${DOMAIN:-}" ]; then
    need_var ACME_EMAIL
    export XUI_SSL_MODE=domain
    export XUI_DOMAIN="$DOMAIN"
    export XUI_ACME_EMAIL="$ACME_EMAIL"
    export XUI_ACME_HTTP_PORT=80
  else
    export XUI_SSL_MODE=none
  fi

  info "запуск официального установщика 3x-ui..."
  bash <(curl -Ls https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh) < /dev/null
  command -v x-ui > /dev/null || fail "установщик отработал, но x-ui не найден — смотри вывод выше"
fi
ok "3x-ui установлен"

# Секреты от установщика (если писал) прячем от мира
[ -f /etc/x-ui/install-result.env ] && chmod 600 /etc/x-ui/install-result.env

# --- Приводим настройки к server.env (env-переменные поддерживаются не всеми версиями) ---
x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" -port "$PANEL_PORT" -webBasePath "$BASE_PATH" > /dev/null
systemctl restart x-ui

# --- Ждём, пока панель поднимется (https если панели включен SSL, иначе http) ---
BASE_URL="http://127.0.0.1:${PANEL_PORT}${BASE_PATH}"
code="000"
for i in $(seq 1 30); do
  if curl -sk -o /dev/null --max-time 3 "https://127.0.0.1:${PANEL_PORT}${BASE_PATH}"; then
    BASE_URL="https://127.0.0.1:${PANEL_PORT}${BASE_PATH}"
    code="200"
    break
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$BASE_URL" || true)"
  if [ "$code" != "000" ]; then break; fi
  sleep 1
done
[ "$code" != "000" ] || fail "панель не отвечает на $BASE_URL (journalctl -u x-ui -n 50)"
ok "панель отвечает локально (HTTP $code): $BASE_URL"

# --- Сертификат домена (для Hysteria2 и подписки) ---
CERT_DIR="/root/cert/${DOMAIN}"
if [ -n "${DOMAIN:-}" ]; then
  if [ -f "$CERT_DIR/fullchain.pem" ] && [ -f "$CERT_DIR/privkey.pem" ]; then
    EXP="$(openssl x509 -enddate -noout -in "$CERT_DIR/fullchain.pem" | cut -d= -f2)"
    ok "сертификат $DOMAIN на месте (истекает: $EXP)"
    crontab -l 2>/dev/null | grep -q acme || warn "в crontab не видно задания acme.sh — проверь автопродление (x-ui -> меню 20)"
  else
    fail "сертификат в $CERT_DIR не найден. Проверь: A-запись $DOMAIN, открыт ли 80/tcp (ufw), запускали ли с XUI_SSL_MODE=domain. Можно выпустить руками: x-ui -> меню 20 -> Get SSL (Domain)"
  fi
fi

# --- fail2ban-интеграция панели (jail 3x-ipl для IP Limit) ---
if x-ui setup-fail2ban > /dev/null 2>&1; then
  ok "панельный fail2ban (IP Limit, jail 3x-ipl) настроен"
else
  warn "x-ui setup-fail2ban не отработал — потом включи IP Limit через меню x-ui (пункт IP Limit)"
fi

stage "3x-ui готов"
