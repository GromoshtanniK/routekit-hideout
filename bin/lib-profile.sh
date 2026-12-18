#!/usr/bin/env bash
# Выбор локального профиля для deploy.sh и утилит bin/. Совместимо с Bash 3.2.

REMOTE_DIR="/root/routekit-hideout"

select_profile() {
  local root="$1"
  PROFILE_NAME="${2:-${VPN_SERVER:-}}"

  if [ -z "$PROFILE_NAME" ]; then
    printf 'Укажи профиль через VPN_SERVER=<имя>. Для нового профиля: bin/generate-config.sh <имя>\n' >&2
    return 1
  fi
  case "$PROFILE_NAME" in
    [!a-zA-Z0-9]*|*[!a-zA-Z0-9._-]*)
      printf 'Недопустимое имя профиля: %s\n' "$PROFILE_NAME" >&2
      return 1
      ;;
  esac

  PROFILE_DIR="$root/private/$PROFILE_NAME"
  PROFILE_ENV="$PROFILE_DIR/server.env"
}

# Общие проверки до SSH и до создания файлов на нечувствительной к регистру ФС.
valid_peer_name() {
  local LC_ALL=C
  [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9@._-]{0,62}$ && "$1" != *..* ]]
}

default_peers() {
  local first="${FIRST_CLIENT_NAME:-main}" names name lower seen=' '
  case "$1" in
    wg) names="${WG_CLIENTS:-$first}" ;;
    awg) names="${AWG_CLIENTS:-$first}" ;;
    *) return 1 ;;
  esac
  read -ra DEFAULT_PEERS <<< "$names"
  for name in "${DEFAULT_PEERS[@]}"; do
    valid_peer_name "$name" || { echo "Недопустимое имя клиента $1" >&2; return 1; }
    lower="$(printf '%s' "$name" | LC_ALL=C tr 'A-Z' 'a-z')"
    [[ "$seen" != *" $lower "* ]] || { echo "Повтор имени клиента $1" >&2; return 1; }
    seen="$seen$lower "
  done
}
