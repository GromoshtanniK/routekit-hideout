#!/usr/bin/env bash
#
# Оркестратор деплоя 3x-ui (VLESS+Reality + Hysteria2) и WireGuard на чистый Ubuntu.
#
#   ./deploy.sh setup <имя>        — создать профиль в private/<имя>/
#   VPN_SERVER=<имя> ./deploy.sh <стадия>  — запустить одну стадию
#   VPN_SERVER=<имя> ./deploy.sh all [--fresh] — полная установка, --fresh сбрасывает БД панели
#   ./deploy.sh list               — список стадий
#
# Если сервер пускает только по паролю — первый же заход спросит пароль,
# поставит публичный ключ (SSH_PUBKEY из server.env) и дальше ходим только по ключу.
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT_DIR="$PWD"
. "$ROOT_DIR/bin/lib-profile.sh"

STAGES="
00-preflight:Проверка сервера (OS, arch, порты, DNS)
05-panel-backup:Проверенный снимок панели в профиле
10-system-update:Обновление системы, при необходимости перезагрузка и ожидание SSH
20-disable-ipv6:Отключение IPv6
30-sysctl-tuning:BBR + тюнинг сети
40-fail2ban:fail2ban (sshd)
50-firewall:UFW-фаервол
60-install-3xui:Установка 3x-ui + сертификат
65-nginx:Сайт и HTTPS-прокси панели без баннеров
70-inbounds:VLESS+Reality, Hysteria2, первый клиент
75-wireguard:Отдельный WireGuard-сервер (wg-quick), клиент с полным трафиком
76-amneziawg:AmneziaWG 3.1 (в all при AWG_ENABLED=1)
90-ssh-harden:Харден SSH (только ключи)
99-checks:Финальные проверки
"

log()  { printf '\033[1;32m[deploy]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[deploy]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[deploy]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
  echo
  echo "Стадии:"
  echo "$STAGES" | awk -F: 'NF>1{printf "  %-18s %s\n", $1, $2}'
}

# ---------- setup ----------
cmd_setup() {
  local name="${1:-${VPN_SERVER:-}}"
  [ -n "$name" ] || die 'Использование: ./deploy.sh setup <имя>'
  select_profile "$ROOT_DIR" "$name"
  umask 077
  mkdir -p "$PROFILE_DIR/wireguard"
  chmod 700 "$ROOT_DIR/private" "$PROFILE_DIR" "$PROFILE_DIR/wireguard"
  [ -f "$PROFILE_ENV" ] || cp server.env.example "$PROFILE_ENV"
  chmod 600 "$PROFILE_ENV"

  # set_var ИМЯ ЗНАЧЕНИЕ — заменить строку или дописать в конец
  set_var() {
    local name="$1" val="$2"
    if grep -qE "^${name}=" "$PROFILE_ENV"; then
      sed -i.bak -E "s|^${name}=.*$|${name}=${val}|" "$PROFILE_ENV" && rm -f "$PROFILE_ENV.bak"
    else
      printf '%s=%s\n' "$name" "$val" >> "$PROFILE_ENV"
    fi
  }
  # gen_if_empty ИМЯ cmd... — сгенерировать, только если пусто/нет
  gen_if_empty() {
    local name="$1"; shift
    local cur val
    cur="$({ grep -E "^${name}=" "$PROFILE_ENV" || true; } | head -1 | cut -d= -f2-)"
    if [ -z "$cur" ]; then
      val="$("$@")"
      set_var "$name" "$val"
      log "сгенерировано ${name}"
    fi
  }
  rand_hex()  { openssl rand -hex "$1"; }
  rand_pass() { openssl rand -base64 24 | tr -d '/=+' | cut -c1-20; }
  rand_port() {
    local p
    while :; do
      p=$(( (0x$(openssl rand -hex 4) % 30000) + 30000 ))
      if [ "$p" -le 65535 ]; then echo "$p"; return; fi
    done
  }

  gen_if_empty PANEL_PORT rand_port
  gen_if_empty PANEL_USER rand_hex 4
  gen_if_empty PANEL_PASS rand_pass
  # BASE_PATH — вида /<hex>/, генерим если пустой или не по формату
  if ! grep -qE '^BASE_PATH=/[0-9a-fA-F]{6,}/[[:space:]]*$' "$PROFILE_ENV"; then
    set_var BASE_PATH "/$(openssl rand -hex 8)/"
    log "сгенерировано BASE_PATH"
  fi

  if grep -Eq '^SERVER_HOST=[[:space:]]*[^#[:space:]]' "$PROFILE_ENV" &&
     grep -Eq '^DOMAIN=[[:space:]]*[^#[:space:]]' "$PROFILE_ENV"; then
    log "профиль готов к деплою: VPN_SERVER=$PROFILE_NAME ./deploy.sh all"
  else
    log "осталось вписать SERVER_HOST= и DOMAIN= в ${PROFILE_ENV#"$ROOT_DIR/"}"
  fi
}

# ---------- helpers ----------
load_env() {
  select_profile "$ROOT_DIR"
  [ -f "$PROFILE_ENV" ] || die "$PROFILE_ENV не найден. Сначала: ./deploy.sh setup $PROFILE_NAME"
  chmod 600 "$PROFILE_ENV" 2>/dev/null || true
  # Парсер с поддержкой инлайн-комментариев (plain source не подходит)
  local line k v
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    case "$line" in *=*) ;; *) continue ;; esac
    k="${line%%=*}"; v="${line#*=}"
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    case "$k" in ''|*[!A-Za-z0-9_]*) continue ;; esac
    eval "$k=\"\$v\""
  done < "$PROFILE_ENV"
  [ -n "${SERVER_HOST:-}" ] || die "SERVER_HOST пуст в $PROFILE_ENV"
  SSH_DEST="${SSH_USER:-root}@${SERVER_HOST}"
  # ControlMaster: одно TCP-соединение на все вызовы (не попадаем под 'ufw limit 22')
  SSH_OPTS="-p ${SSH_PORT:-22} -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
    -o ControlMaster=auto -o ControlPath=${HOME}/.ssh/cm-vpn-%r@%h-%p -o ControlPersist=10m"
  SSH_CMD="ssh ${SSH_OPTS}"
}

ssh_with_key() {
  ssh -n -p "${SSH_PORT:-22}" -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
    -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    -o ControlMaster=no -o ControlPath=none -o BatchMode=yes \
    -o PreferredAuthentications=publickey "$SSH_DEST" "$@"
}

remove_bootstrap_password() (
  local file="$PROFILE_ENV" link tmp
  if ! grep -Eq '^[[:space:]]*SSH_PASS[[:space:]]*=' "$file"; then
    return 0
  fi
  while [ -L "$file" ]; do
    link="$(readlink "$file")" || return 1
    case "$link" in
      /*) file="$link" ;;
      *)  file="${file%/*}/$link" ;;
    esac
  done
  umask 077
  tmp="$(mktemp "${file}.XXXXXX")" || return 1
  trap 'rm -f "$tmp"' EXIT
  awk '!/^[[:space:]]*SSH_PASS[[:space:]]*=/' "$file" > "$tmp" && mv -f "$tmp" "$file"
)

ensure_key_auth() {
  if ! ssh_with_key true 2>/dev/null; then
    local copy_cmd=(ssh-copy-id)
    SSH_PUBKEY="${SSH_PUBKEY:-$HOME/.ssh/id_ed25519.pub}"
    SSH_PUBKEY="${SSH_PUBKEY/#\~/$HOME}"
    [ -f "$SSH_PUBKEY" ] || die "нет файла ключа '$SSH_PUBKEY' — укажи SSH_PUBKEY= в server.env"
    if [ -n "${SSH_PASS:-}" ]; then
      command -v sshpass >/dev/null 2>&1 || die 'для автоматического ввода пароля нужен sshpass'
      copy_cmd=(sshpass -e ssh-copy-id)
    fi
    log "вход по ключу недоступен — устанавливаем публичный ключ для $SSH_DEST"
    SSHPASS="${SSH_PASS:-}" "${copy_cmd[@]}" -i "$SSH_PUBKEY" -p "${SSH_PORT:-22}" \
      -o StrictHostKeyChecking=accept-new -o ControlMaster=no -o ControlPath=none \
      "$SSH_DEST" || die "ssh-copy-id не смог установить ключ — проверь пароль и доступность $SSH_DEST"
    ssh_with_key true || die 'не удалось подтвердить вход по ключу на новом SSH-соединении'
    log 'готово: вход по ключу подтверждён'
  fi
  remove_bootstrap_password || die "не удалось удалить пароль бутстрапа из $PROFILE_ENV"
  unset SSH_PASS
}

sync_repo() {
  log "синхронизация скриптов на ${SERVER_HOST}:${REMOTE_DIR}"
  # на чистой Ubuntu rsync нет — ставим при первом заходе
  $SSH_CMD "$SSH_DEST" "command -v rsync >/dev/null || (apt-get update -qq && apt-get install -y -qq rsync)"
  $SSH_CMD "$SSH_DEST" "mkdir -p $REMOTE_DIR"
  # Активный API переключаем только после проверки нового порта в стадии 60.
  rsync -a --exclude=/api.sh -e "ssh ${SSH_OPTS}" "$ROOT_DIR/scripts/" "$SSH_DEST:$REMOTE_DIR/scripts/"
  rsync -a -e "ssh ${SSH_OPTS}" "$PROFILE_ENV" "$SSH_DEST:$REMOTE_DIR/server.env"
  # права: только root (macOS rsync не умеет --chmod, поэтому отдельно)
  $SSH_CMD "$SSH_DEST" "chmod -R go-rwx $REMOTE_DIR"
}

# В stdout стадии 05 только архив либо явный ответ об отсутствии базы.
backup_panel() (
  set -e
  umask 077
  local dir="$PROFILE_DIR/backups" tmp
  mkdir -p "$dir"
  chmod 700 "$dir"
  tmp="$(mktemp -d "$dir/$(date +%Y%m%d-%H%M%S).XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT
  $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/05-panel-backup.sh" > "$tmp/panel.tar.gz" || die "Не удалось получить снимок панели"
  if printf 'empty\n' | cmp -s - "$tmp/panel.tar.gz"; then
    echo empty
    exit 0
  fi
  # Разрешаем только известные файлы и сверяем весь список хешей.
  cd "$tmp"
  local files=(x-ui.db) contents check
  contents="$(tar tzf panel.tar.gz)" || die 'Некорректный архив панели'
  case "$contents" in
    $'SHA256SUMS\nx-ui.db') ;;
    $'SHA256SUMS\nx-ui.db\nnode_token_key.json') files+=(node_token_key.json) ;;
    *) die 'Неожиданный состав снимка панели' ;;
  esac
  for file in SHA256SUMS "${files[@]}"; do
    tar xOzf panel.tar.gz "$file" > "$file" && [ -s "$file" ] || die "Не удалось извлечь $file"
  done
  shasum -a 256 "${files[@]}" | cmp -s - SHA256SUMS || die 'Контрольные суммы снимка не совпали'
  check="$(sqlite3 -readonly x-ui.db 'PRAGMA integrity_check;')" || die 'Не удалось прочитать локальный снимок SQLite'
  [ "$check" = ok ] || die 'Локальный снимок SQLite не прошёл проверку целостности'
  mv "$tmp/panel.tar.gz" "$tmp.tar.gz" || die "Не удалось сохранить снимок"
  log "Снимок панели: $tmp.tar.gz" >&2
  echo present
)

run_stage() {
  local script="$1"; shift
  local name="${script%%-*}"
  log "=== стадия ${name}: $(echo "$STAGES" | awk -F: -v n="${script%.sh}" '$1==n{print $2}') ==="
  case "$name" in
    05) snapshot="$(backup_panel)" ;;
    10)
      $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/$script"
      reboot_if_required
      ;;
    60)
      if [ -z "$snapshot" ]; then snapshot="$(backup_panel)"; fi
      $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/$script $mode $snapshot"
      rsync -a -e "ssh ${SSH_OPTS}" "$ROOT_DIR/scripts/api.sh" "$SSH_DEST:$REMOTE_DIR/scripts/api.sh"
      ;;
    *) $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/$script" ;;
  esac
}

reboot_if_required() {
  local before after status attempt deadline
  local uuid='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
  $SSH_CMD "$SSH_DEST" 'test -e /run/reboot-required' || {
    status=$?
    if [ "$status" = 1 ]; then return 0; fi
    die "не удалось проверить /run/reboot-required (SSH $status)"
  }
  before="$($SSH_CMD "$SSH_DEST" 'cat /proc/sys/kernel/random/boot_id')" || die 'не удалось прочитать boot_id'
  [[ "$before" =~ $uuid ]] || die 'некорректный boot_id, перезагрузка отменена'

  log "Ubuntu требует перезагрузки. Перезагружаю сервер и жду SSH до 5 минут."
  # Старый ControlMaster не должен принять соединения следующей стадии.
  $SSH_CMD -O stop "$SSH_DEST" 2>/dev/null || true
  ssh_with_key 'systemctl --no-block reboot' || {
    status=$?
    [ "$status" = 255 ] || die "systemctl reboot завершился с кодом $status"
    warn 'SSH отключился во время перезагрузки. Проверяю смену boot_id.'
  }

  # SSH может ответить до остановки старой системы или во время старта новой.
  # Интервал учитывает ограничение частоты подключений ufw limit.
  deadline=$((SECONDS + 300))
  for attempt in {1..30}; do
    sleep 10
    if after="$(ssh_with_key 'case "$(systemctl is-system-running)" in
      running|degraded) cat /proc/sys/kernel/random/boot_id ;;
      *) exit 1 ;;
    esac' 2>/dev/null)" && [[ "$after" =~ $uuid && "$after" != "$before" ]]; then
      log 'Сервер перезагрузился, вход по SSH-ключу работает.'
      return 0
    fi
    if (( SECONDS >= deadline )); then break; fi
    if (( attempt % 3 == 0 )); then log 'Жду новой загрузки сервера и доступа по SSH…'; fi
  done
  die 'Не удалось подтвердить перезагрузку за 5 минут. Проверь сервер в консоли хостера и доступ по SSH.'
}

# ---------- main ----------
[ $# -ge 1 ] || { usage; exit 1; }
CMD="$1"

case "$CMD" in
  setup) [ "$#" -le 2 ] || die 'Использование: ./deploy.sh setup <имя>'; cmd_setup "${2:-}"; exit 0 ;;
  list) [ "$#" = 1 ] || die 'list не принимает аргументы'; usage; exit 0 ;;
  all) [ "$#" = 1 ] || { [ "$#" = 2 ] && [ "$2" = --fresh ]; } || die 'Использование: ./deploy.sh all [--fresh]' ;;
  [0-9][0-9]*)
    [ "$#" = 1 ] || die 'Укажи одну стадию без флагов'
    SCRIPT=''
    while IFS=: read -r stage _; do
      if [ "$CMD" = "$stage" ] || [ "$CMD" = "${stage%%-*}" ]; then SCRIPT="$stage.sh"; break; fi
    done <<< "$STAGES"
    [ -n "$SCRIPT" ] && [ -f "scripts/$SCRIPT" ] || die "нет такой стадии: $CMD (см. ./deploy.sh list)"
    ;;
  *) die "нет такой команды: $CMD" ;;
esac

load_env
mode=keep
snapshot=''
if [ "${2:-}" = --fresh ]; then mode=fresh; warn 'После бэкапа база панели будет сброшена'; fi
ensure_key_auth

case "$CMD" in
  all)
    # Порядок важен: фаервол до установки (80/tcp для ACME), ssh-harden в конце.
    ORDER="00-preflight 05-panel-backup 10-system-update 20-disable-ipv6 30-sysctl-tuning 40-fail2ban 50-firewall 60-install-3xui 65-nginx 70-inbounds 75-wireguard 76-amneziawg 90-ssh-harden 99-checks"
    for s in $ORDER; do
      if [ "$s" = "76-amneziawg" ] && [ "${AWG_ENABLED:-0}" != 1 ]; then
        continue
      fi
      # SSH_HARDEN=0 — стадия 90 не запускается совсем (проверка была после run_stage и не работала)
      if [ "$s" = "90-ssh-harden" ] && [ "${SSH_HARDEN:-1}" = "0" ]; then
        log "стадия 90-ssh-harden пропущена (SSH_HARDEN=0)"
        continue
      fi
      sync_repo
      run_stage "${s}.sh"
      case "$s" in
        90-ssh-harden)
          # Свежее соединение мимо ControlMaster и без пароля: доказывает, что ключ работает
          log "проверка: свежее SSH-соединение без пароля..."
          ssh_with_key true \
            || die "вход по ключу отвалился после хардена! Консоль хостера: rm /etc/ssh/sshd_config.d/99-vpn-hardening.conf && systemctl reload ssh"
          log "SSH по ключу жив."
          ;;
      esac
    done
    log "Готово. Панель: https://${DOMAIN:-$SERVER_HOST}:${PANEL_PORT}${BASE_PATH}"
    log "Клиенты: bin/client.sh list (с тем же профилем)"
    ;;
  *)
    sync_repo
    run_stage "$SCRIPT"
    ;;
esac
