#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"
. "$SELF_DIR/panel-state.sh"
umask 077

case "${1:-}" in
  commit|rollback)
    [ -s "$old/transaction" ] && [ "$(cat "$old/transaction")" = "${2:-}" ] ||
      fail "не найдена ожидаемая установка в $old"
    if [ "$1" = rollback ]; then
      restore_panel "$old"
      ok "Возвращены предыдущая сборка и база панели"
    fi
    rm -rf "$old"
    ;;
  restore)
    need_var DOMAIN
    [ ! -e "$old" ] || fail "обнаружена незавершённая установка в $old"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    cat > "$tmp/archive.tar.gz"
    python3 "$SELF_DIR/panel_archive.py" unpack "$tmp/archive.tar.gz" "$tmp/panel" "$DOMAIN"
    rm -f "$tmp/archive.tar.gz"
    capture_panel
    trap 'code=$?; rm -rf "$tmp"; rollback_panel "$code"' EXIT
    restore_panel "$tmp/panel"
    # Не теряем изменения, сделанные после выбранного снимка.
    previous="$(mktemp -d "$dir.before-restore.XXXXXXXX")"
    mv "$old" "$previous/panel"
    trap - EXIT
    rm -rf "$tmp"
    ok "Панель восстановлена. Состояние до восстановления: $previous/panel"
    ;;
  *) fail 'Используй deploy.sh restore <архив>' ;;
esac
