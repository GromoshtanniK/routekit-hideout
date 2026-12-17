#!/usr/bin/env bash
# Проверка миграции без панели, SSH и реальных данных.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/site.sh

migrate() {
  jq -ec --arg domain clock.test --arg dest "127.0.0.1:$SITE_PORT" --arg root "$SITE_ROOT" \
    --argjson vless 443 --argjson hy2 443 -f scripts/site-inbound.jq
}

vless='{"remark":"vless-reality","port":443,"protocol":"vless",
  "settings":{"clients":[{"email":"sample"}]},
  "streamSettings":{"security":"reality","realitySettings":{
    "target":"old.invalid:443","dest":"old.invalid:443","xver":1,
    "serverNames":["old.invalid"],"privateKey":"sample","shortIds":["ab"],
    "settings":{"publicKey":"sample","serverName":"old.invalid"}}}}'
hy2='{"remark":"hysteria2","port":443,"protocol":"hysteria",
  "streamSettings":{"security":"tls","network":"hysteria",
    "hysteriaSettings":{"version":2,"auth":"sample","masquerade":{"type":"proxy","url":"https://old.invalid/"}}}}'

v="$(migrate <<< "$vless")"
h="$(migrate <<< "$hy2")"
jq -e '.settings.clients[0].email=="sample" and
  (.streamSettings.realitySettings | .dest=="127.0.0.1:18443" and .target==null and .xver==0 and
    .serverNames==["clock.test"] and .privateKey=="sample" and .shortIds==["ab"] and
    .settings=={publicKey:"sample",serverName:"clock.test"})' <<< "$v" >/dev/null
jq -e '.streamSettings.hysteriaSettings ==
  {version:2,auth:"sample",masquerade:{type:"file",dir:"/var/www/routekit"}}' <<< "$h" >/dev/null
[ "$(migrate <<< "$v")" = "$v" ]
[ "$(migrate <<< "$h")" = "$h" ]
for change in '.port=123' '.protocol="http"' '.nodeId=3' 'del(.streamSettings.realitySettings.privateKey)'; do
  if jq "$change" <<< "$vless" | migrate >/dev/null 2>&1; then exit 1; fi
done
echo 'Миграция сайта и повторный запуск — OK'
