#!/usr/bin/env bash
# Стадия 40: fail2ban для защиты SSH.
# Jail панели (3x-ipl для IP Limit) добавит сама через `x-ui setup-fail2ban` на этапе установки.
. "$(dirname "$0")/lib.sh"

stage "fail2ban"

IGNORE="127.0.0.1/8 ::1"
[ -n "${ADMIN_IP:-}" ] && IGNORE="$IGNORE ${ADMIN_IP}"

cat > /etc/fail2ban/jail.local <<EOF
# Сгенерировано routekit-hideout
[DEFAULT]
# На свежих Ubuntu нет /var/log/auth.log — читаем события из systemd
backend = systemd
banaction = nftables-multiport
banaction_allports = nftables-allports
ignoreip = ${IGNORE}
bantime  = 2h
findtime = 15m
maxretry = 4

[sshd]
enabled = true
port = ${SSH_PORT:-22}
EOF

systemctl enable --now fail2ban
systemctl restart fail2ban
sleep 2
fail2ban-client status sshd > /dev/null || fail "jail sshd не поднялся: journalctl -u fail2ban -n 30"
ok "fail2ban работает, jail sshd (порт ${SSH_PORT:-22}), баны через nftables"
fail2ban-client status sshd | sed 's/^/    /'
