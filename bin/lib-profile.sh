#!/usr/bin/env bash
# Выбор локального профиля для deploy.sh и утилит bin/. Совместимо с Bash 3.2.

REMOTE_DIR="/root/routekit-hideout"

select_profile() {
  local root="$1" requested="${2:-${VPN_SERVER:-}}" legacy="${ENV_FILE:-}"
  local candidate='' parent file
  PROFILE_NAME="$requested"

  if [ -z "$requested" ] && [ -n "$legacy" ]; then
    case "$legacy" in
      */server.env)
        parent="${legacy%/*}"
        PROFILE_NAME="${parent##*/}"
        ;;
      *)
        file="${legacy##*/}"
        case "$file" in
          server.env.*) PROFILE_NAME="${file#server.env.}" ;;
          server.env) ;;
          *) PROFILE_NAME="${file%.*}" ;;
        esac
        ;;
    esac
    case "$legacy" in
      /*) candidate="$legacy" ;;
      *)  candidate="$root/$legacy" ;;
    esac
  fi

  if [ -z "$PROFILE_NAME" ]; then
    printf 'Укажи профиль через VPN_SERVER=<имя>. Для нового профиля: ./deploy.sh setup <имя>\n' >&2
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
  if [ -n "$candidate" ]; then
    case "$legacy" in
      server.env.*|private/server.env.*)
        [ ! -f "$candidate" ] || PROFILE_ENV="$candidate"
        ;;
      *) PROFILE_ENV="$candidate" ;;
    esac
  fi
}
