#!/usr/bin/env bash
# Стадия 10: полное обновление системы + автоматические security-обновления + базовые пакеты.
. "$(dirname "$0")/lib.sh"

stage "Обновление системы"
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
apt-get -y autoremove --purge

# Автоматические обновления безопасности
apt-get -y install unattended-upgrades curl wget jq ufw fail2ban nftables \
  sqlite3 openssl ca-certificates rsync chrony || fail "не установились базовые пакеты"
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
systemctl enable --now unattended-upgrades chrony 2>/dev/null || systemctl enable --now unattended-upgrades

# Дефолтные пулы Ubuntu 26.04 — NTS (TCP/4465, режут провайдеры) и с опцией prefer,
# т.е. ОБЯЗАТЕЛЬНЫЕ: пока NTS недостижим, chrony не синхронизируется ни с кем
# ("no required source in selectable sources"). Заменяем на обычные пулы +
# фолбэк по IPv4-адресам (DNS не нужен, IPv6 отключён).
cat > /etc/chrony/sources.d/ubuntu-ntp-pools.sources <<'EOF'
# Перезаписано routekit-hideout: без NTS/prefer (NTS-KE TCP/4465 недостижим)
pool 0.ntp.ubuntu.com iburst maxsources 2
pool 1.ntp.ubuntu.com iburst maxsources 2
EOF
cat > /etc/chrony/sources.d/vpn-fallback.sources <<'EOF'
# Сгенерировано routekit-hideout: фолбэк-источники по IPv4
server 162.159.200.1 iburst
server 216.239.35.0 iburst
server 17.253.34.123 iburst
EOF
systemctl restart chrony 2>/dev/null || true
timedatectl set-ntp true 2>/dev/null || true

ok "система обновлена, unattended-upgrades + chrony включены"

if [ -e /run/reboot-required ]; then
  warn "требуется перезагрузка (/run/reboot-required) — deploy.sh остановит прогон"
fi
