#!/usr/bin/env bash
# Управление клиентами (обёртка над серверной scripts/clients.sh).
#
#   bin/client.sh add masha --gb 50 --days 30 --ips 3
#   bin/client.sh list
#   bin/client.sh links masha
#   bin/client.sh del masha
. "$(dirname "$0")/lib-local.sh"

# безопасность аргументов, уходящих в ssh-команду
for a in "$@"; do case "$a" in *[!\ a-zA-Z0-9@._:/=?-]*) echo "недопустимый аргумент: $a" >&2; exit 1 ;; esac; done

# скрипты должны быть на сервере (деплой их синкает)
remote "test -f $REMOTE_DIR/scripts/clients.sh" 2>/dev/null \
  || { echo "на сервере нет $REMOTE_DIR/scripts — запусти любую стадию ./deploy.sh (напр. 99-checks)" >&2; exit 1; }

exec ssh -p "$SSH_PORT" "$SSH_DEST" "bash $REMOTE_DIR/scripts/clients.sh" "$@"
