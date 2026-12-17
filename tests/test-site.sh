#!/usr/bin/env bash
# Проверка миграции без панели, SSH и реальных данных.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/site.sh

migrate() {
  jq -ec --arg domain clock.test --arg dest "127.0.0.1:$SITE_PORT" --arg upstream "unix://$SITE_SOCKET" \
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
  {version:2,auth:"sample",masquerade:{type:"proxy",url:"unix:///run/routekit-hy2.sock",rewriteHost:false}}' <<< "$h" >/dev/null
[ "$(migrate <<< "$v")" = "$v" ]
[ "$(migrate <<< "$h")" = "$h" ]
# Миграция предыдущей версии, в которой Xray читал файл напрямую.
file_mode="$(jq '.streamSettings.hysteriaSettings.masquerade = {type:"file",dir:"/var/www/routekit"}' <<< "$hy2")"
[ "$(migrate <<< "$file_mode")" = "$h" ]
for change in '.port=123' '.protocol="http"' '.nodeId=3' 'del(.streamSettings.realitySettings.privateKey)'; do
  if jq "$change" <<< "$vless" | migrate >/dev/null 2>&1; then exit 1; fi
done
echo 'Миграция сайта и повторный запуск — OK'

# Отключённый Reality не может принять запрос браузера на TCP.
if problem="$(jq '.enable=false' <<< "$vless" | migrate 2>&1)"; then
  echo 'Не обнаружен отключённый vless-reality' >&2
  exit 1
fi
[[ "$problem" == *'vless-reality выключен'* ]]
[ "$(jq '.enable=false' <<< "$hy2" | migrate | jq -r '.enable')" = false ]

[ "$(site_listener 'nginx version: nginx/1.24.0 (Ubuntu)')" = 'listen 127.0.0.1:18443 ssl http2;' ]
[ "$(site_listener 'nginx version: nginx/1.25.0')" = 'listen 127.0.0.1:18443 ssl http2;' ]
for release in 1.25.1 1.28.3; do
  [ "$(site_listener "nginx version: nginx/$release (Ubuntu)")" = $'listen 127.0.0.1:18443 ssl;\n    http2 on;' ]
done

# Штатный вывод установки скрыт, при сбое диагностика и код ошибки сохраняются.
[ -z "$(site_quiet bash -c 'echo progress; echo progress >&2' 2>&1)" ]
if problem="$(site_quiet bash -c 'echo diagnostic >&2; exit 42' 2>&1)"; then
  exit 1
else
  [ "$?" = 42 ] && [ "$problem" = diagnostic ] || exit 1
fi
echo 'Отключённый Reality, HTTP/2 и диагностика установки — OK'
