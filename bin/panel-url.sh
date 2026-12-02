#!/usr/bin/env bash
# Показать адрес панели и креды (из server.env)
. "$(dirname "$0")/lib-local.sh"

echo "Панель:   http://${SERVER_HOST}:${PANEL_PORT}${BASE_PATH}"
echo "Логин:    ${PANEL_USER}"
echo "Пароль:   ${PANEL_PASS}"
[ -n "${DOMAIN:-}" ] && echo "Домен:    ${DOMAIN}"
echo
echo "Если задан ADMIN_IP — панель открыта только с него (или только с сервера: ssh -L)."
