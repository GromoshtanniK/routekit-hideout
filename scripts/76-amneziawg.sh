#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"
stage "AmneziaWG 3.1"
need_var SERVER_HOST
python3 "$SELF_DIR/awg_params.py" "$ENV_FILE"
dest=/usr/local/lib/routekit-awg
unit=routekit-awg.service
port=${AWG_PORT:-51821}
[[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || fail "Некорректный AWG_PORT"
[ -c /dev/net/tun ] || fail "Нет /dev/net/tun"
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] || fail "Сначала запусти стадию 75 для IP forwarding"
if ! systemctl is-active --quiet "$unit"; then
  ! ip link show awg0 &>/dev/null || fail "awg0 занят"
  [ -z "$(ss -H -uln "sport = :$port")" ] || fail "UDP $port занят"
fi
bash "$SELF_DIR/awg-build.sh"
install -m755 "$SELF_DIR/peers.py" "$SELF_DIR/awg_params.py" "$SELF_DIR/awg.py" "$SELF_DIR/awg-network.sh" "$dest/"
python3 "$dest/awg.py" init "${DOMAIN:-$SERVER_HOST}" "$port" "${AWG_SUBNET:-10.77.0.0/16}"
cat > "/etc/systemd/system/$unit" <<UNIT
[Unit]
Description=RouteKit AmneziaWG 3.1
After=network-online.target ufw.service
Wants=network-online.target

[Service]
ExecStart=$dest/amneziawg-go -f awg0
ExecStartPost=/usr/bin/python3 $dest/awg.py start
ExecStartPost=$dest/awg-network.sh
ExecStopPost=-$dest/awg-network.sh stop
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now "$unit"
"$dest/awg-network.sh" firewall
read -ra names <<< "${AWG_CLIENTS:-$FIRST_CLIENT_NAME}"
python3 "$dest/awg.py" configure "$ENV_FILE" "${names[@]}"
ok "awg0, UDP $port"
