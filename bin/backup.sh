#!/usr/bin/env bash
# Бэкап конфигурации сервера в ./backups/<host>-<date>.tar.gz
# (БД панели с клиентами, сертификаты, jail, sysctl-тюнинг.)
. "$(dirname "$0")/lib-local.sh"

umask 077
mkdir -p "$ROOT/backups"
OUT="$ROOT/backups/${SERVER_HOST}-$(date +%Y%m%d-%H%M%S).tar.gz"

remote 'set --
for path in /etc/routekit-awg /etc/ssh/sshd_config.d/00-vpn-hardening.conf; do
  if test -e "$path"; then set -- "$@" "$path"; fi
done
tar czf - "$@" /etc/x-ui /root/cert /etc/fail2ban/jail.local \
  /etc/sysctl.d/99-disable-ipv6.conf /etc/sysctl.d/99-vpn-tuning.conf \
  /etc/wireguard /etc/sysctl.d/99-vpn-wireguard.conf 2>/dev/null' > "$OUT"
chmod 600 "$OUT"

size="$(du -h "$OUT" | awk '{print $1}')"
[ -s "$OUT" ] || { echo "бэкап пустой — что-то пошло не так" >&2; exit 1; }
echo "Готово: $OUT ($size)"
