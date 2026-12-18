#!/usr/bin/env bash
# Стадия 10 в локальном каталоге, без root, apt и изменения локалей хоста.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,scripts,etc/apt/apt.conf.d,etc/chrony/sources.d}
cp scripts/lib.sh "$tmp/scripts/"
sed "s|/etc/|$tmp/etc/|g;s|/run/reboot-required|$tmp/reboot-required|g" \
  scripts/10-system-update.sh >"$tmp/scripts/10-system-update.sh"
cd "$tmp"
export PATH="$tmp/bin:$PATH"
cat >bin/apt-get <<'MOCK'
#!/bin/sh
[ "$LC_ALL" = C ] && [ "$LANG" = C ] || exit 1
case " $* " in *" locales "*) touch installed ;; esac
MOCK
cat >bin/locale <<'MOCK'
#!/bin/sh
[ "$1" = -a ] && cat available
MOCK
cat >bin/locale-gen <<'MOCK'
#!/bin/sh
set -e
test -f installed
test "$1" = --keep-existing
grep -qx 'en_US.UTF-8 UTF-8' etc/locale.gen
echo generated >>calls
if [ ! -f broken ]; then echo en_US.utf8 >>available; fi
MOCK
for cmd in timedatectl systemctl; do printf '#!/bin/sh\nexit 0\n' >"bin/$cmd"; done
chmod +x bin/*

printf 'C\nC.utf8\nfr_FR.utf8\n' >available
printf 'fr_FR.UTF-8 UTF-8\n# en_US.UTF-8 UTF-8\n' >etc/locale.gen
echo LANG=fr_FR.UTF-8 >etc/locale.conf
run_stage() {
  LC_ALL= LANG=en_US.UTF-8 bash scripts/10-system-update.sh >/dev/null
}
run_stage
run_stage
[ "$(wc -l <calls)" -eq 1 ]
[ "$(grep -cx 'en_US.UTF-8 UTF-8' etc/locale.gen)" = 1 ]
grep -qx 'fr_FR.UTF-8 UTF-8' etc/locale.gen
grep -qx 'LANG=fr_FR.UTF-8' etc/locale.conf
echo C >available
touch broken
if run_stage 2>/dev/null; then echo 'Не обнаружена ошибка генерации локали'; exit 1; fi
[ "$(grep -cx 'en_US.UTF-8 UTF-8' etc/locale.gen)" = 1 ]
echo 'Локаль en_US.UTF-8, повторный запуск и проверка результата — OK'
