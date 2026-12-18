#!/usr/bin/env bash
# Создать только новый private/<имя>/server.env. Не требует SSH.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/bin/lib-profile.sh"
[ "$#" = 1 ] && [ -n "$1" ] || { echo 'Использование: bin/generate-config.sh <имя>' >&2; exit 1; }
select_profile "$root" "$1"
if [ -e "$PROFILE_ENV" ] || [ -L "$PROFILE_ENV" ]; then
  echo "private/$PROFILE_NAME/server.env уже существует. Файл оставлен без изменений."
  exit 0
fi

umask 077
mkdir -p "$PROFILE_DIR"
tmp="$(mktemp "$PROFILE_DIR/.server.env.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

random_port() {
  local hex
  hex="$(openssl rand -hex 4)" || return 1
  echo $((30000 + 0x$hex % 30000))
}

panel_port="$(random_port)"
sub_port="$(random_port)"
while [ "$sub_port" = "$panel_port" ]; do sub_port="$(random_port)"; done
user="$(openssl rand -hex 4)"
password="$(openssl rand -hex 16)"
base_path="$(openssl rand -hex 16)"
sub_path="$(openssl rand -hex 16)"

sed -e "s|^PANEL_PORT=$|PANEL_PORT=$panel_port|" \
    -e "s|^PANEL_USER=$|PANEL_USER=$user|" \
    -e "s|^PANEL_PASS=$|PANEL_PASS=$password|" \
    -e "s|^BASE_PATH=$|BASE_PATH=/$base_path/|" \
    -e "s|^SUB_PORT=$|SUB_PORT=$sub_port|" \
    -e "s|^SUB_PATH=$|SUB_PATH=/$sub_path/|" \
    "$root/server.env.example" > "$tmp"
# Если параллельный запуск уже создал файл, ln не перезапишет его.
ln "$tmp" "$PROFILE_ENV"
echo "Заполни SERVER_HOST и DOMAIN в private/$PROFILE_NAME/server.env"
