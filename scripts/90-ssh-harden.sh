#!/usr/bin/env bash
# Стадия 90: харден SSH. Только ключи, root только по ключу, никакого X11/агентов.
# Проверяем конфиг валидатором до перезагрузки sshd, сессию не рвём (reload).
. "$(dirname "$0")/lib.sh"

stage "Харден SSH"

CONF_DIR=/etc/ssh/sshd_config.d
mkdir -p "$CONF_DIR"
# Бывают образы провайдеров без Include — тогда drop-ins не читаются вовсе,
# а в самом sshd_config стоит PasswordAuthentication yes. Вставляем Include
# ПЕРВОЙ строкой: sshd берёт первое встреченное значение, до hardcoded-строк.
if ! grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config 2>/dev/null; then
  cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak-vpn
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
  grep -q '^Include /etc/ssh/sshd_config.d' /etc/ssh/sshd_config \
    || fail "не получилось вставить Include в /etc/ssh/sshd_config (бэкап: sshd_config.bak-vpn)"
  warn "в sshd_config не было Include sshd_config.d — вставлен первой строкой (бэкап: /etc/ssh/sshd_config.bak-vpn)"
fi

# sshd применяет ПЕРВОЕ встреченное значение, а Include стоит первой строкой sshd_config
# и drop-ins читаются в лексическом порядке. Поэтому наш файл обязан сортироваться
# раньше всех — прежде всего раньше 50-cloud-init.conf (PasswordAuthentication yes),
# которым провайдеры включают парольный вход. 00- гарантирует приоритет.
rm -f "$CONF_DIR/99-vpn-hardening.conf"   # старое имя из ранних версий — убрать
CONF="$CONF_DIR/00-vpn-hardening.conf"
cat > "$CONF" <<'EOF'
# Сгенерировано routekit-hideout — только ключи
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitRootLogin prohibit-password
X11Forwarding no
AllowAgentForwarding no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
chmod 644 "$CONF"

# Валидация до применения
sshd -t || fail "sshd -t ругается на конфиг — файл не применён, разбирайся: $CONF"

systemctl reload ssh 2>/dev/null || systemctl reload sshd || fail "не перечитался sshd"

# Контрольная проверка активных значений: sshd -T обязан показать пароли off,
# иначе нас перебил чужой drop-in (см. ls $CONF_DIR)
eff_pw="$(sshd -T 2>/dev/null | awk '/^passwordauthentication /{print $2}')"
[ "$eff_pw" = "no" ] || fail "sshd -T даёт passwordauthentication=${eff_pw} — чей-то drop-in сортируется раньше $CONF (ls $CONF_DIR)"
sshd -T 2>/dev/null | grep -E '^(passwordauthentication|permitrootlogin|pubkeyauthentication) ' | sed 's/^/    /'
ok "sshd перечитан: пароли запрещены, вход только по ключам"
warn "если что-то пойдёт не так — консоль хостера + rm $CONF && systemctl reload ssh"
