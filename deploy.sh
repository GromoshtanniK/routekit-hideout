#!/usr/bin/env bash
#
# Оркестратор деплоя 3x-ui (VLESS+Reality + Hysteria2) и туннелей WireGuard и AmneziaWG на Ubuntu.
#
#   bin/generate-config.sh <имя>   — создать новый private/<имя>/server.env
#   ./deploy.sh setup <имя>        — проверить локальный профиль
#   VPN_SERVER=<имя> ./deploy.sh <стадия>  — запустить одну стадию
#   VPN_SERVER=<имя> ./deploy.sh all [--fresh] — полная установка, --fresh сбрасывает БД панели
#   VPN_SERVER=<имя> ./deploy.sh restore <архив.tar.gz> — вернуть панель из снимка
#   ./deploy.sh list               — список стадий
#
# Если сервер пускает только по паролю — первый же заход спросит пароль,
# поставит публичный ключ (SSH_PUBKEY из server.env) и дальше ходим только по ключу.
#
set -euo pipefail

CALLER_DIR="$PWD"
cd "$(dirname "$0")"
ROOT_DIR="$PWD"
. "$ROOT_DIR/bin/lib-profile.sh"

STAGES="
00-preflight:Проверка сервера (OS, arch, порты, DNS)
05-panel-backup:Снимок 3x-ui, Xray, базы и конфигурации служб
10-system-update:Обновление системы, при необходимости перезагрузка и ожидание SSH
20-disable-ipv6:Отключение IPv6
30-sysctl-tuning:BBR + тюнинг сети
40-fail2ban:fail2ban (sshd)
50-firewall:UFW-фаервол
60-install-3xui:Установка 3x-ui + сертификат
65-nginx:Сайт и HTTPS-прокси панели без баннеров
70-inbounds:VLESS+Reality, Hysteria2, первый клиент
75-wireguard:WireGuard (wg0) и конфиги клиентов
76-amneziawg:AmneziaWG 3.1 (awg0) и конфиги клиентов
90-ssh-harden:Харден SSH (только ключи)
99-checks:Финальные проверки
"

log()  { printf '\033[1;32m[deploy]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[deploy]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[deploy]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
  echo
  echo "Стадии:"
  echo "$STAGES" | awk -F: 'NF>1{printf "  %-18s %s\n", $1, $2}'
}

# ---------- helpers ----------
load_env() {
  select_profile "$ROOT_DIR" "${1:-}"
  [ -f "$PROFILE_ENV" ] || die "$PROFILE_ENV не найден. Сначала: bin/generate-config.sh $PROFILE_NAME"
  # Обязательные поля должны быть в файле выбранного сервера.
  unset SERVER_HOST DOMAIN PANEL_PORT PANEL_USER PANEL_PASS BASE_PATH SUB_PORT SUB_PATH
  unset FIRST_CLIENT_NAME WG_CLIENTS AWG_CLIENTS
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
}

require_fields() {
  local field
  for field in "$@"; do
    [ -n "${!field:-}" ] || die "Заполни $field в ${PROFILE_ENV#"$ROOT_DIR/"}"
  done
}

prepare_ssh() {
  chmod 600 "$PROFILE_ENV"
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

select_site() {
  SITE_HTML="$PROFILE_DIR/index.html"
  if [ ! -e "$SITE_HTML" ] && [ ! -L "$SITE_HTML" ]; then
    SITE_HTML="$ROOT_DIR/scripts/index.html"
  fi
  [ -f "$SITE_HTML" ] && [ -s "$SITE_HTML" ] && [ ! -L "$SITE_HTML" ] ||
    die "нужен непустой обычный файл $SITE_HTML"
}

sync_repo() {
  log "синхронизация скриптов на ${SERVER_HOST}:${REMOTE_DIR}"
  # на чистой Ubuntu rsync нет — ставим при первом заходе
  $SSH_CMD "$SSH_DEST" "command -v rsync >/dev/null || (apt-get update -qq && apt-get install -y -qq rsync)"
  $SSH_CMD "$SSH_DEST" "mkdir -p $REMOTE_DIR"
  # Активный API переключаем только после проверки нового порта в стадии 60.
  rsync -a --exclude=/api.sh --exclude=/index.html -e "ssh ${SSH_OPTS}" "$ROOT_DIR/scripts/" "$SSH_DEST:$REMOTE_DIR/scripts/"
  case "$1" in
    65-*|70-*|99-*)
      rsync -ac -e "ssh ${SSH_OPTS}" "$SITE_HTML" "$SSH_DEST:$REMOTE_DIR/scripts/index.html" ;;
    76-*)
      local profiles="$PROFILE_DIR/awg-profiles.ini"
      if [ -f "$profiles" ] && [ ! -L "$profiles" ]; then
        chmod 600 "$profiles"
        rsync -ac -e "ssh ${SSH_OPTS}" "$profiles" "$SSH_DEST:$REMOTE_DIR/awg-profiles.ini"
      elif [ -e "$profiles" ] || [ -L "$profiles" ]; then
        die 'awg-profiles.ini должен быть обычным файлом'
      else
        $SSH_CMD "$SSH_DEST" "rm -f $REMOTE_DIR/awg-profiles.ini"
      fi ;;
  esac
  rsync -ac -e "ssh ${SSH_OPTS}" "$PROFILE_ENV" "$SSH_DEST:$REMOTE_DIR/server.env"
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
  python3 "$ROOT_DIR/scripts/panel_archive.py" verify "$tmp/panel.tar.gz" "$DOMAIN" ||
    die 'Не удалось проверить полный снимок панели'
  mv "$tmp/panel.tar.gz" "$tmp.tar.gz" || die "Не удалось сохранить снимок"
  log "Снимок панели: $tmp.tar.gz" >&2
  echo present
)

finish_panel() {
  $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/panel-recovery.sh $1 $transaction"
}

abort_panel() {
  local code=$?
  trap - EXIT
  warn 'Обновление не завершено. Возвращаю прежнюю сборку 3x-ui и базу.'
  finish_panel rollback || warn 'Откат не подтверждён. Проверь /etc/x-ui.routekit-old на сервере.'
  exit "$code"
}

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
      if [ "$CMD" = all ] && [ "$snapshot" = present ]; then
        transaction="$(openssl rand -hex 16)"
      fi
      $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/$script $mode $snapshot${transaction:+ $transaction}"
      if [ -n "$transaction" ]; then trap abort_panel EXIT; fi
      rsync -a -e "ssh ${SSH_OPTS}" "$ROOT_DIR/scripts/api.sh" "$SSH_DEST:$REMOTE_DIR/scripts/api.sh"
      ;;
    75|76)
      local proto=wg
      if [ "$name" = 76 ]; then proto=awg; fi
      $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/$script"
      VPN_SERVER="$PROFILE_NAME" "$ROOT_DIR/bin/tunnel.sh" "$proto" save-defaults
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
SCRIPT=''

case "$CMD" in
  setup) [ "$#" -le 2 ] || die 'Использование: ./deploy.sh setup <имя>' ;;
  restore)
    [ "$#" = 2 ] || die 'Использование: ./deploy.sh restore <архив.tar.gz>'
    case "$2" in /*) archive="$2" ;; *) archive="$CALLER_DIR/$2" ;; esac
    [ -s "$archive" ] && [ -f "$archive" ] || die 'Архив не найден или пуст'
    ;;
  list) [ "$#" = 1 ] || die 'list не принимает аргументы'; usage; exit 0 ;;
  all) [ "$#" = 1 ] || { [ "$#" = 2 ] && [ "$2" = --fresh ]; } || die 'Использование: ./deploy.sh all [--fresh]' ;;
  [0-9][0-9]*)
    [ "$#" = 1 ] || die 'Укажи одну стадию без флагов'
    while IFS=: read -r stage _; do
      if [ "$CMD" = "$stage" ] || [ "$CMD" = "${stage%%-*}" ]; then SCRIPT="$stage.sh"; break; fi
    done <<< "$STAGES"
    [ -n "$SCRIPT" ] && [ -f "scripts/$SCRIPT" ] || die "нет такой стадии: $CMD (см. ./deploy.sh list)"
    ;;
  *) die "нет такой команды: $CMD" ;;
esac

if [ "$CMD" = setup ]; then load_env "${2:-}"; else load_env; fi
require_fields SERVER_HOST
if [ "$CMD" = restore ]; then
  require_fields DOMAIN
  python3 "$ROOT_DIR/scripts/panel_archive.py" verify "$archive" "$DOMAIN" || die 'Архив не прошёл проверку'
fi
case "${SCRIPT:-$CMD}" in
  setup|all|00-*|05-*|60-*|65-*|70-*|75-*|99-*) require_fields DOMAIN ;;
esac
case "${SCRIPT:-$CMD}" in
  setup|all|00-*|50-*|60-*|65-*|70-*|99-*) require_fields PANEL_PORT SUB_PORT SUB_PATH ;;
esac
case "${SCRIPT:-$CMD}" in
  setup|all|60-*|70-*) require_fields BASE_PATH PANEL_USER PANEL_PASS ;;
esac
case "${SCRIPT:-$CMD}" in setup|all|65-*|70-*|99-*) select_site ;; esac
case "${SCRIPT:-$CMD}" in setup|all|75-*) default_peers wg ;; esac
case "${SCRIPT:-$CMD}" in
  setup|all|76-*)
    default_peers awg
    python3 "$ROOT_DIR/scripts/awg_params.py" "$PROFILE_ENV" ;;
esac
if [ "$CMD" = setup ]; then
  log "Профиль проверен. Для деплоя: VPN_SERVER=$PROFILE_NAME ./deploy.sh all"
  exit 0
fi
prepare_ssh
mode=keep
snapshot=''
transaction=''
if [ "${2:-}" = --fresh ]; then mode=fresh; warn 'После бэкапа база панели будет сброшена'; fi
ensure_key_auth

case "$CMD" in
  restore)
    sync_repo restore
    $SSH_CMD "$SSH_DEST" "cd $REMOTE_DIR && bash scripts/panel-recovery.sh restore" < "$archive"
    ;;
  all)
    # Порядок важен: фаервол до установки (80/tcp для ACME), ssh-harden в конце.
    ORDER="00-preflight 05-panel-backup 10-system-update 20-disable-ipv6 30-sysctl-tuning 40-fail2ban 50-firewall 60-install-3xui 65-nginx 70-inbounds 75-wireguard 76-amneziawg 90-ssh-harden 99-checks"
    for s in $ORDER; do
      # SSH_HARDEN=0 — стадия 90 не запускается совсем (проверка была после run_stage и не работала)
      if [ "$s" = "90-ssh-harden" ] && [ "${SSH_HARDEN:-1}" = "0" ]; then
        log "стадия 90-ssh-harden пропущена (SSH_HARDEN=0)"
        continue
      fi
      sync_repo "$s"
      run_stage "${s}.sh"
      case "$s" in
        70-inbounds)
          if [ -n "$transaction" ]; then
            # При потере ответа во время фиксации не выполняем повторную операцию.
            trap - EXIT
            finish_panel commit || die "Не удалось подтвердить обновление. Проверь /etc/x-ui.routekit-old"
          fi
          ;;
        90-ssh-harden)
          # Свежее соединение мимо ControlMaster и без пароля: доказывает, что ключ работает
          log "проверка: свежее SSH-соединение без пароля..."
          ssh_with_key true \
            || die "вход по ключу отвалился после хардена! Консоль хостера: rm /etc/ssh/sshd_config.d/00-vpn-hardening.conf && systemctl reload ssh"
          log "SSH по ключу жив."
          ;;
      esac
    done
    log "Готово. Панель: https://${DOMAIN}:${PANEL_PORT}${BASE_PATH}"
    log "Клиенты: bin/client.sh list (с тем же профилем)"
    ;;
  *)
    sync_repo "$SCRIPT"
    run_stage "$SCRIPT"
    ;;
esac
