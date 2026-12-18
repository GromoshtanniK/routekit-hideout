#!/usr/bin/env bash
[ "$#" -gt 0 ] || set -- conf
exec "$(dirname "$0")/tunnel.sh" wg "$@"
