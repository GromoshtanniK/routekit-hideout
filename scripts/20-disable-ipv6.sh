#!/usr/bin/env bash
# Стадия 20: полное отключение IPv6 (sysctl) + IPv4-only для apt.
. "$(dirname "$0")/lib.sh"

stage "Отключение IPv6"

cat > /etc/sysctl.d/99-disable-ipv6.conf <<'EOF'
# IPv6 отключён намеренно (см. routekit-hideout)
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
sysctl --system > /dev/null || true

# apt не пытается ходить по v6 (не тормозит на недоступных зеркалах)
cat > /etc/apt/apt.conf.d/99force-ipv4 <<'EOF'
Acquire::ForceIPv4 "true";
EOF

# Проверка
left="$(ip -6 addr show 2>/dev/null | grep -c 'inet6 .* scope global' || true)"
if sysctl -n net.ipv6.conf.all.disable_ipv6 | grep -q 1; then
  ok "net.ipv6.conf.all.disable_ipv6 = 1, глобальных v6-адресов: $left"
else
  fail "IPv6 не отключился — посмотри вывод sysctl --system"
fi
