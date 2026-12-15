#!/usr/bin/env bash
# Стадия 50: UFW. То же, что делает пункт 23 меню x-ui (Firewall Management).
# Открыто только нужное: SSH (с rate-limit), ACME, инбаунды, панель, подписка.
. "$(dirname "$0")/lib.sh"

stage "Фаервол (UFW)"

need_var PANEL_PORT
SSH_PORT="${SSH_PORT:-22}"
SUB_PORT="${SUB_PORT:-2096}"
VLESS_PORT="${VLESS_PORT:-443}"
HY2_PORT="${HY2_PORT:-443}"

ufw --force reset > /dev/null
ufw default deny incoming
ufw default allow outgoing

# SSH с защитой от брутфорса на уровне ufw (6 соединений / 30 сек на адрес)
ufw limit "${SSH_PORT}/tcp" comment 'ssh'

# 80/tcp — выпуск и продление сертификата (acme.sh, HTTP-01)
ufw allow 80/tcp comment 'acme http-01'

# Инбаунды
ufw allow "${VLESS_PORT}/tcp" comment 'vless+reality'
ufw allow "${HY2_PORT}/udp" comment 'hysteria2'

# Панель и подписка: только для админского IP, если задан
if [ -n "${ADMIN_IP:-}" ]; then
  ufw allow from "${ADMIN_IP}" to any port "${PANEL_PORT}" proto tcp comment '3x-ui panel'
  ufw allow from "${ADMIN_IP}" to any port "${SUB_PORT}"  proto tcp comment '3x-ui sub'
  info "панель/подписка доступны только с ${ADMIN_IP}"
else
  ufw allow "${PANEL_PORT}/tcp" comment '3x-ui panel'
  ufw allow "${SUB_PORT}/tcp" comment '3x-ui sub'
fi

# WireGuard (стадия 75): UDP-порт, форвардинг из туннеля наружу и NAT для клиентов.
# Правила живут здесь, а не в wg0.conf: повторный прогон пересобирает их заново.
WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="${WG_SUBNET:-10.13.13.0/24}"
WG_IF=wg0
WG_NAT_TAG=vpn-wg                      # метка нашего MASQUERADE в iptables
WAN_IF="$(ip -4 route show default | awk '{print $5; exit}')"
[ -n "$WAN_IF" ] || fail "не нашли интерфейс по умолчанию (нужен для правил WireGuard)"
ufw allow "${WG_PORT}/udp" comment 'wireguard'
# ufw по умолчанию дропает routed-трафик (DEFAULT_FORWARD_POLICY=DROP).
# Ответы назад в туннель принимает ufw-before-forward (conntrack RELATED,ESTABLISHED).
ufw route allow in on "${WG_IF}" out on "${WAN_IF}" comment 'wireguard -> wan'

# NAT для клиентов: блок в before.rules — штатный способ ufw задавать произвольные правила.
# 'ufw reset' выше восстанавливает файл по умолчанию, поэтому блок переносится каждый прогон.
BR=/etc/ufw/before.rules
awk -v s="$WG_SUBNET" -v w="$WAN_IF" -v t="$WG_NAT_TAG" '
  /^# BEGIN routekit-hideout: wireguard-nat$/ {skip=1}
  /^# END routekit-hideout: wireguard-nat$/ {skip=0; next}
  skip {next}
  /^\*filter/ && !done {
    if (prev != "") print ""
    print "# BEGIN routekit-hideout: wireguard-nat"
    print "*nat"
    print ":POSTROUTING ACCEPT [0:0]"
    print "-A POSTROUTING -s " s " -o " w " -m comment --comment " t " -j MASQUERADE"
    print "COMMIT"
    print "# END routekit-hideout: wireguard-nat"
    done=1
  }
  {prev=$0; print}
' "$BR" > "$BR.vpn-tmp" && cat "$BR.vpn-tmp" > "$BR" && rm -f "$BR.vpn-tmp"
grep -q '^# BEGIN routekit-hideout: wireguard-nat$' "$BR" || fail "не смогли вставить NAT-блок в $BR"
info "NAT ${WG_SUBNET} -> ${WAN_IF} (MASQUERADE)"

# ufw reset и повторный enable НЕ чистят таблицу nat (MANAGE_BUILTINS=no): MASQUERADE
# из before.rules дописывается при каждом включении. Сносим свои старые копии (находим
# по метке, так что смена WG_SUBNET или интерфейса тоже подхватится), ufw загрузит одну.
# Совпадений может не быть (чистая машина) — это нормально; ошибка самого удаления — нет.
while read -r r; do
  iptables -t nat -D POSTROUTING $r
done < <(iptables -t nat -S POSTROUTING | grep -E -- "--comment \"?${WG_NAT_TAG}\"? " \
  | sed -e 's/^-A POSTROUTING //' -e 's/"//g' || true)
ufw --force enable
WG_NAT_COUNT="$(iptables -t nat -S POSTROUTING | grep -cE -- "--comment \"?${WG_NAT_TAG}\"? ")"
[ "$WG_NAT_COUNT" = 1 ] || warn "MASQUERADE WireGuard встречается ${WG_NAT_COUNT} раз (нужно 1) — смотри iptables -t nat -S"
ufw status verbose | sed 's/^/    /'
ok "ufw включён; SSH=${SSH_PORT}/tcp, 80/tcp, ${VLESS_PORT}/tcp, ${HY2_PORT}/udp, ${WG_PORT}/udp, панель=${PANEL_PORT}/tcp, sub=${SUB_PORT}/tcp"

# Восстановить правила уже установленного AWG после ufw reset.
if [ -f /etc/routekit-awg/state.json ] && [ -x /usr/local/lib/routekit-awg/awg-network.sh ]; then
  /usr/local/lib/routekit-awg/awg-network.sh firewall
fi
