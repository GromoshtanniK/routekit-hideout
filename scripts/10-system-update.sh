#!/usr/bin/env bash
# Стадия 10: полное обновление системы + автоматические security-обновления + базовые пакеты.
. "$(dirname "$0")/lib.sh"

stage "Обновление системы"
# SSH может передать LANG=en_US.UTF-8 ещё до установки локали.
export DEBIAN_FRONTEND=noninteractive LC_ALL=C LANG=C

apt-get update -y
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
apt-get -y autoremove --purge

# Автоматические обновления безопасности
apt-get -y install unattended-upgrades curl wget jq ufw fail2ban nftables \
  sqlite3 openssl ca-certificates rsync chrony locales || fail "не установились базовые пакеты"

# Добавляем локаль для следующих SSH-сессий, сохраняя системный язык.
has_en_us_utf8() {
  locale -a | grep -Eix 'en_US\.utf-?8' >/dev/null
}
if ! has_en_us_utf8; then
  if ! grep -Eq '^[[:space:]]*en_US\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)' /etc/locale.gen; then
    printf '\nen_US.UTF-8 UTF-8\n' >> /etc/locale.gen
  fi
  locale-gen --keep-existing
  has_en_us_utf8 || fail "после locale-gen локаль en_US.UTF-8 недоступна"
fi
ok "локаль en_US.UTF-8 доступна"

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
  warn "Ubuntu требует перезагрузки (/run/reboot-required)"
fi
