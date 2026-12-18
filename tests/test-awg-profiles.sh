#!/usr/bin/env bash
# Real local CLI and deploy, isolated from the network and user profiles.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,scripts,private/test}
cp deploy.sh "$tmp/"
cp awg-profiles.ini.example "$tmp/"
cp bin/{lib-profile,lib-local,tunnel,awg}.sh "$tmp/bin/"
cp scripts/{awg_params.py,76-amneziawg.sh} "$tmp/scripts/"
cd "$tmp"
export VPN_SERVER=test PATH="$tmp/bin:$PATH"
cat >bin/ssh <<'MOCK'
#!/bin/bash
echo "${!#}" >>trace
case "${!#}" in
  *' export '*) printf '[Interface]\nPrivateKey = sample\n[Peer]\nEndpoint = example.org:1234\n' ;;
  *'rm -f '*'/awg-profiles.ini') rm -f uploaded ;;
esac
MOCK
cat >bin/rsync <<'MOCK'
#!/bin/bash
case "${!#}" in
  */awg-profiles.ini) cp "${@: -2:1}" uploaded ;;
esac
MOCK
chmod +x bin/ssh bin/rsync
cat >private/test/server.env <<'PROFILE'
SERVER_HOST=example.org
AWG_CLIENTS=phone desk
AWG_JC=7
AWG_I1=<b 0xaaff1234>
AWG_HEADER_PROTECTION_KEY=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=
PROFILE
ini=private/test/awg-profiles.ini
bin/awg.sh init-profiles >/dev/null
[ -n "$(find "$ini" -perm 0600)" ]
bin/awg.sh preview >/dev/null
cat >"$ini" <<'INI'
[server]
RekeyTimeout = 5-7
[profile mobile]
MTU = 1330
PersistentKeepalive = 21-26
[client phone]
Profile = mobile
MTU = 1340
INI
cp "$ini" saved
bin/awg.sh init-profiles >/dev/null
cmp -s "$ini" saved
bin/awg.sh preview >preview
grep -q mobile preview
grep -qx 'MTU = 1340' preview
grep -qx 'PersistentKeepalive = 21-26' preview
grep -qx 'RekeyTimeout = 5-7' preview
grep -qx 'Jc = 7' preview
if grep -Eq 'aaff1234|AAECAw|PrivateKey|example.org' preview; then exit 1; fi
bin/awg.sh preview desk >preview
grep -qx 'PersistentKeepalive = 17-25' preview
[ "$(grep -cx 'S4 = 32' preview)" = 2 ]
[ "$(grep -cx 'ContentPaddingAddition = 16-128' preview)" = 2 ]
if bin/awg.sh preview ../invalid >/dev/null 2>&1 || [ -e trace ]; then exit 1; fi
cp "$ini" good
sed 's/^\[server\]$/[server]\
DisableCookies = 1/' good > "$ini"
bin/awg.sh preview >preview 2>warning
grep -q DisableCookies warning
cp good "$ini"
echo 'S1 = 14' >>"$ini"
if bash deploy.sh 76 >/dev/null 2>&1 || [ -e trace ]; then exit 1; fi
rm "$ini"
ln -s server.env "$ini"
if bash deploy.sh 76 >/dev/null 2>&1 || [ -e trace ]; then exit 1; fi
rm "$ini"
cp good "$ini"
bash deploy.sh 76 >/dev/null
cmp -s "$ini" uploaded
rm "$ini"
bash deploy.sh 76 >/dev/null
[ ! -e uploaded ]
echo 'Предпросмотр AWG без SSH и секретов, передача и сброс профилей — OK'
