# Вход — полный инбаунд 3x-ui. Меняем только настройки собственного сайта.
if .nodeId != null and .nodeId != 0 then error("инбаунд на другой ноде")
elif .remark == "vless-reality" and .protocol == "vless"
     and .streamSettings.security == "reality" and .port == $vless then
  if .enable == false then
    error("vless-reality выключен в 3x-ui (id=\(.id)). Для HTTPS на TCP \($vless) включи его в панели и повтори стадию 70.")
  else . end
  | .streamSettings.realitySettings |= (
    if .privateKey == null then error("нет ключа Reality") else . end
    | .dest = $dest | .type = "unix" | del(.target) | .xver = 0 | .serverNames = [$domain]
    | if .settings.serverName? != null then .settings.serverName = $domain else . end
  )
elif .remark == "hysteria2" and .protocol == "hysteria" and .port == $hy2
     and .streamSettings.network == "hysteria" and .streamSettings.security == "tls" then
  .streamSettings.hysteriaSettings.masquerade = {type:"proxy", url:$upstream, rewriteHost:false}
else error("проверьте протокол и порт инбаунда " + .remark) end
