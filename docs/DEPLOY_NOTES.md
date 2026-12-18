# Технические заметки деплоя (проверено на живом сервере)

Исходная проверенная конфигурация до добавления прокси панели:
**Ubuntu 26.04, 3x-ui v3.11.0, ядро — форк Xray-core 26.10.21 с hysteria/tuic/masque/tun.**
Назначение файла: повторная установка (в т.ч. на новом сервере и с нуля) проходит без сюрпризов.

## Установщик 3x-ui

- Официальный `install.sh` умеет полный non-interactive через env:
  `XUI_NONINTERACTIVE=1`, `XUI_USERNAME`, `XUI_PASSWORD`, `XUI_PANEL_PORT`,
  `XUI_WEB_BASE_PATH`, `XUI_SSL_MODE=domain|ip|none`, `XUI_DOMAIN`,
  `XUI_ACME_EMAIL`, `XUI_ACME_HTTP_PORT`, `XUI_ENABLE_FAIL2BAN`.
- При `XUI_SSL_MODE=domain` установщик сам ставит acme.sh, выпускает LE-сертификат
  (standalone HTTP-01 на 80/tcp), кладёт его в `/root/cert/<домен>/{fullchain,privkey}.pem`,
  вешает серт на панель (панель становится **https**) и на подписку, пишет креды в
  `/etc/x-ui/install-result.env` (600).
- Стадия 60 запускает установщик каждый раз. При действующем сертификате
  использует `XUI_SSL_MODE=none` и затем назначает существующие файлы командой
  `x-ui cert`. Временное условие systemd задерживает старт до настройки localhost.
  Обычная установка возвращает базу после остановки, включая последние записи.
  При ошибке стадия пытается вернуть исходные файлы панели. Бинарник не откатывается.
- Стадия 65 создаёт `routekit-panel.conf` для прокси с проверкой сертификата
  backend и передачей заголовков WebSocket. Запрос `<BASE_PATH>sponsors`
  получает пустой список, вложенные пути спонсоров получают 404.
- `x-ui setup-fail2ban` настраивает панельный jail `3x-ipl` (IP Limit).

## API панели (v3.11)

- База API — `https://<DOMAIN>:<PANEL_BACKEND_PORT><базовый путь>` без последнего слеша. curl использует `--resolve` на 127.0.0.1 и проверяет TLS.
- **CSRF нужен уже на логин**: сначала `GET /csrf-token` (ставит сессионную куку),
  затем `POST /login` (JSON `{username,password}`) с кукой + заголовком `X-CSRF-Token`.
  Без токена логин молча отвечает `403` с пустым телом.
- После логина взять свежий `/csrf-token` для авторизованной сессии — все unsafe-POST
  идут с `X-CSRF-Token`. (Альтернатива: Bearer-токен из Settings → Security → API Token,
  он CSRF- exempt; токен печатается установщиком в `install-result.env`.)
- Схема в `inbounds/add` — вложенный JSON (строковая форма — легаси).
- Клиенты — first-class сущности: `POST /panel/api/clients/add` c
  `{client:{email,enable,totalGB,expiryTime,limitIp,flow?}, inboundIds:[...]}`.
  Секреты (uuid для vless, password/auth для hy2) **генерирует панель**.
  Один клиент живёт сразу в нескольких инбаундах. Управление: `/clients/list`,
  `/clients/update/{email}`, `/clients/del/{email}`, трафик — `/clients/traffic/{email}`.
- Ссылки клиента: `GET /panel/api/clients/subLinks/<subId>`. Панель подставляет хост
  `localhost` (таблица `nodes` пуста, shareAddrStrategy=node) — мы чиним хост на домен
  регэкспом `s|@[^:/?]*:|@<домен>:|`.

## Схема Hysteria2-инбаунда (главная грабля)

Протокол называется **`hysteria`**, не `hysteria2` (валидатор: `vmess vless trojan
shadowsocks wireguard hysteria http mixed tunnel tun mtproto amneziawg tuic masque`).
Версия 2 задаётся дважды — в settings и в транспорте:

```json
{
  "port": 443, "protocol": "hysteria",
  "settings": {"version": 2},
  "streamSettings": {
    "network": "hysteria",
    "security": "tls",
    "hysteriaSettings": {
      "version": 2, "auth": "<случайный серверный пароль>", "udpIdleTimeout": 60,
      "masquerade": {"type": "proxy", "url": "unix:///run/routekit-hy2.sock", "rewriteHost": false}
    },
    "tlsSettings": {"certificates": [{"certificateFile": "...", "keyFile": "..."}]}
  }
}
```

Без `network:"hysteria"` + `hysteriaSettings` ядро падает в цикл:
`proxy/hysteria: not hysteria transport` (exit 23). Порт UDP ядро выбирает само по транспорту.

Встроенный прокси Xray передаёт обычные HTTP/3-запросы в nginx через
Unix-сокет с исходным заголовком Host. TLS для HTTP/3 завершается в Xray.
Стадия 70 проверяет содержимое страницы через сокет до смены настроек панели.
Режим `file` и прежний внешний URL заменяются при обновлении инбаунда.
В этом виртуальном сервере nginx сжатие отключено, чтобы автоматическая
распаковка в прокси оставляла одинаковыми ETag и Content-Length для обоих путей.

## VLESS + Reality

- Ключи x25519 генерим своим бинарником: `/usr/local/x-ui/bin/xray-linux-* x25519`.
  **Форк печатает** `PrivateKey: ...` и `Password (PublicKey): ...` — парсить по этим
  префиксам (ванильный xray писал `Private key:`/`Public key:`).
- В `realitySettings` вложенный объект `settings:{publicKey, fingerprint, spiderX}`
  панель сохраняет для генерации ссылок — не выкидывать.
- Для существующего инбаунда стадия 70 читает `GET /panel/api/inbounds/get/<id>`,
  меняет настройки сайта и вызывает `POST /panel/api/inbounds/update/<id>` только при отличиях.
  Обрабатываются локальные инбаунды с именами `vless-reality` и `hysteria2`.
- В `realitySettings` задаём `serverNames: [DOMAIN]`, `type: "unix"`,
  `dest: "/run/routekit-reality.sock"` и `xver: 0`. Reality принимает путь к сокету,
  а HTTP-прокси Hysteria2 принимает URL с префиксом `unix://`.
  nginx завершает TLS от Reality и принимает обычный HTTP от Hysteria2 на отдельном
  сокете. Оба слушателя описаны в `/etc/nginx/conf.d/routekit.conf`.
- Проверка после применения — HTTPS с проверкой сертификата и сравнением ответа
  с `scripts/index.html`. Для отдельной проверки Hysteria2 снаружи используй
  `curl --http3-only -fsS "https://$DOMAIN/" | cmp - scripts/index.html` с curl, поддерживающим HTTP/3.

## Инфраструктурные грабли

| Грабли | Решение в репе |
|---|---|
| `ufw limit 22/tcp` рвёт частые ssh-подключения (kex reset) | ControlMaster-мультиплексирование в `deploy.sh` и `bin/lib-local.sh` |
| хостер выдаёт только пароль, ключей нет | `ensure_key_auth` в `deploy.sh`: `ssh-copy-id` по SSH_PUBKEY (один ввод пароля, мастер-сессия живёт 10m), затем контрольный вход `BatchMode=yes`; после стадии 90 — проверка свежим соединением мимо ControlMaster |
| fail2ban 1.1: экшен называется `nftables-multiport` (ед. число) | `jail.local` в стадии 40 |
| Ubuntu без /var/log/auth.log | `backend = systemd` в jail |
| macOS rsync не знает `--chmod=Du=...` | права отдельным `ssh chmod -R go-rwx` |
| macOS bash 3.2 | без mapfile/ассоц. массивов/`${var,,}` |
| Инлайн-комментарии в server.env ломают `source` | собственный парсер (обрезает `#...`, тримит) |
| Свежие Ubuntu (26.04) не в списке версий | числовое сравнение >= 20.04 |
| Порты заняты нашими же x-ui/xray при повторном прогоне | preflight различает свои процессы |
| acme слушает 80/tcp только в момент продления | ufw правило есть, слушателя в checks не требуем |
| `50-cloud-init.conf` (PasswordAuthentication yes) перебивает наш drop-in: sshd применяет ПЕРВОЕ значение, Include — первая строка sshd_config, drop-ins читаются лексически | файл называется `00-vpn-hardening.conf` (раньше всех), после reload стадия 90 фейлится, если `sshd -T` не показывает `passwordauthentication no` |
| chrony Ubuntu 26.04: пулы с `nts prefer` — источники ОБЯЗАТЕЛЬНЫЕ; NTS-KE (TCP/4465) режется провайдером → "no required source in selectable sources", часы не синхронизируются вообще | стадия 10 перезаписывает `ubuntu-ntp-pools.sources` без nts/prefer + фолбэк-серверы по IPv4 (`vpn-fallback.sources`) |
| провайдер переиспользует IP: в known_hosts остаётся ключ прошлого владельца (HOST IDENTIFICATION HAS CHANGED) | `ssh-keygen -R <ip>` перед первым коннектом |
| на выданном по паролю сервере ключей нет | `ensure_key_auth` в deploy.sh: `ssh-copy-id` (один ввод пароля) → дальше только ключ (см. выше) |
| SSH может ответить до фактической перезагрузки после стадии 10 | При наличии `/run/reboot-required` оркестратор запрашивает одну перезагрузку, затем через новые SSH-соединения проверяет смену `boot_id` и состояние systemd (`running` или `degraded`). По таймауту в 5 минут останавливается. |
| установщик 3x-ui калечит аккаунт acme.sh: `invalid account URL .../acme/chall/...`, доменная папка исчезает, CSR `asn1: sequence truncated` → серта в `/root/cert/<домен>/` нет, стадия 60 FAIL | `rm -rf ~/.acme.sh/<домен>_ecc ~/.acme.sh/ca/acme-v02.api.letsencrypt.org` → `acme.sh --register-account -m admin@<домен> --server letsencrypt` → `--issue --standalone -d <домен> --keylength ec-256` → `--install-cert` в `/root/cert/<домен>/{fullchain,privkey}.pem` → `x-ui setting -webCert/-webCertKey` + restart (SSL панели). Дальше стадия 60 проходит как есть |
| образ провайдера без `Include sshd_config.d` в sshd_config (PasswordAuthentication yes захардкожен в теле) → drop-ins не читаются вообще | стадия 90 сама вставляет Include ПЕРВОЙ строкой (бэкап `/etc/ssh/sshd_config.bak-vpn`); если нет — `sed -i '1i Include /etc/ssh/sshd_config.d/*.conf'` |
| WireGuard на образе с AppArmor-профилем `wg-quick`: вызов `ufw` из `PostUp` в `wg0.conf` падает с `Permission denied`, юнит не стартует | правила WireGuard живут в стадии 50 (ufw), а не в `wg0.conf`: `ufw allow <WG_PORT>/udp`, `ufw route allow in on wg0 out on <wan>`, NAT — блок в `/etc/ufw/before.rules` |
| `ufw reset`, `ufw enable` и `systemctl restart ufw` НЕ чистят таблицу nat (MANAGE_BUILTINS=no): `MASQUERADE` из `before.rules` дописывается при каждом включении; сырые правила `iptables` во встроенных цепочках переживают reset | стадия 50 перед `enable` сносит свои старые копии MASQUERADE (находит по метке `-m comment --comment vpn-wg`); дубль после ручного `ufw reload` безвреден, следующий прогон стадии 50 его убирает. Правил вне ufw не оставлять |
| `install /dev/stdin <файл>` падает с `No such file or directory`, если файл назначения уже существует — то есть только на повторном прогоне | ключи WireGuard пишутся через `umask 077` + перенаправление, приватный — через временный файл и `mv` (стадия 75) |
| Порт может выглядеть свободным, хотя его держит другой wg-интерфейс: ядро разрешает двум wg делить порт (SO_REUSEADDR), а wg без пиров не открывает сокет и в `ss` не виден | «свой» слушатель в стадиях 00 и 75 — только `wg0` с тем же ListenPort; иначе порт считается занятым |
| `VPN_SERVER=<имя> ./deploy.sh <стадия>` или `VPN_SERVER=<имя> bin/<утилита>` | `bin/lib-profile.sh` выбирает `private/<имя>/server.env` |

## Идемпотентность

Все стадии можно гонять повторно (`./deploy.sh all`):
- 10–50: конфиги перезаписываются тем же содержимым;
- 60: установленная панель не переустанавливается, settings повторно применяются;
- 70: существующие инбаунды/клиенты не дублируются (поиск по remark/email);
- 90: drop-in sshd перезаписывается, `sshd -t` до reload;
- порядок фиксирован: фаервол до установки (80/tcp нужен ACME), ssh-harden последним
  (deploy.sh после него проверяет живость SSH).

## Пути на сервере

- Панель/ядро: `/usr/local/x-ui/`, CLI: `/usr/bin/x-ui`, БД: `/etc/x-ui/x-ui.db` (sqlite)
- Кониг ядра: `/usr/local/x-ui/bin/config.json`, логи: `/var/log/x-ui`
- Серты: `/root/cert/<домен>/`, acme.sh: `/root/.acme.sh/` (cron-продление)
- Наши скрипты: `/root/routekit-hideout/` (600, root-only)
