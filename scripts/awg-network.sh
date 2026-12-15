#!/usr/bin/env bash
set -euo pipefail
read -r port subnet < <(python3 /usr/local/lib/routekit-awg/awg.py network)
wan=$(ip -4 route show default | awk 'NR==1 {print $5}')
[ -n "$wan" ]
if [ "${1:-}" = firewall ]; then
  ufw allow "$port/udp" comment 'amneziawg'
  ufw route allow in on awg0 out on "$wan" from "$subnet" comment 'amneziawg -> wan'
fi
rule=(-s "$subnet" -o "$wan" -m comment --comment vpn-awg -j MASQUERADE)
if [ "${1:-}" = stop ]; then
  iptables -w -t nat -D POSTROUTING "${rule[@]}"
elif ! iptables -w -t nat -C POSTROUTING "${rule[@]}" 2>/dev/null; then
  iptables -w -t nat -A POSTROUTING "${rule[@]}"
fi
