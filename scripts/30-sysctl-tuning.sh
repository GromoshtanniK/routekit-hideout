#!/usr/bin/env bash
# Стадия 30: BBR + fq, сетевые буферы (важно для QUIC/Hysteria2), лимиты.
# Ровно то же, что делает пункт 26 меню x-ui (Enable BBR), плюс буферы.
. "$(dirname "$0")/lib.sh"

stage "BBR и тюнинг сети"

# Модуль bbr на всякий случай грузим при старте
printf 'tcp_bbr\n' > /etc/modules-load.d/tcp_bbr.conf
modprobe tcp_bbr 2>/dev/null || true

cat > /etc/sysctl.d/99-vpn-tuning.conf <<'EOF'
# --- BBR ---
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# --- Буферы: длинные жирные каналы и QUIC (Hysteria2) ---
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.ipv4.tcp_rmem = 4096 87380 33554432
net.ipv4.tcp_wmem = 4096 65536 33554432
net.ipv4.udp_mem = 8388608 12582912 16777216
net.core.netdev_max_backlog = 16384
net.core.somaxconn = 8192

# --- Прочее ---
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_keepalive_time = 600
vm.swappiness = 10
fs.file-max = 262144
EOF
sysctl --system > /dev/null || true

cat > /etc/security/limits.d/99-vpn-nofile.conf <<'EOF'
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
EOF

CC="$(sysctl -n net.ipv4.tcp_congestion_control)"
QD="$(sysctl -n net.core.default_qdisc)"
[ "$CC" = "bbr" ] || fail "congestion control = $CC, а не bbr (ядро слишком старое?)"
[ "$QD" = "fq" ]  || warn "qdisc = $QD (хотелось fq)"
ok "congestion control: bbr, qdisc: $QD, буферы до 32M"
