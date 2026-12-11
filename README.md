# RouteKit Hideout

`routekit-hideout` разворачивает VPN-сервер на чистой Ubuntu. Панель **3x-ui**
управляет **VLESS + Reality** и **Hysteria2**, а **WireGuard** работает отдельным
сервисом.

Репа основана на официальной документации 3x-ui:
[GitHub](https://github.com/MHSanaei/3x-ui) · [docs.sanaei.dev](https://docs.sanaei.dev/)
(установка — non-interactive официальным скриптом, инбаунды/клиенты — REST API панели,
BBR/фаервол/fail2ban — как в меню `x-ui`).

## Что делает

| Стадия | Что происходит |
|---|---|
| `00-preflight` | Ubuntu ≥ 20.04, arch, диск, порты 80/443 свободны, A-запись домена → IP сервера |
| `10-system-update` | `apt full-upgrade`, unattended-upgrades, chrony, базовые пакеты |
| `20-disable-ipv6` | sysctl-ом полностью + `Acquire::ForceIPv4` для apt |
| `30-sysctl-tuning` | **BBR + fq**, буферы до 32M (под QUIC), fastopen, swappiness |
| `40-fail2ban` | jail `sshd` (systemd-backend, баны через nftables) |
| `50-firewall` | UFW: только SSH (rate-limit), 80 (ACME), 443/tcp, 443/udp, WireGuard (udp + форвардинг + NAT), панель, подписка |
| `60-install-3xui` | официальный установщик (non-interactive), креды/порт/базовый путь, LE-сертификат, `setup-fail2ban` |
| `70-inbounds` | через API панели: **VLESS+Reality** (443/TCP) и **Hysteria2** (443/UDP, LE-серт), первый клиент, TLS подписки |
| `75-wireguard` | отдельный **WireGuard**-сервер (`wireguard-tools`, `wg-quick@wg0`, вне панели), клиенты из `WG_CLIENTS` (по умолчанию один) с полным трафиком; правила — в стадии 50 |
| `90-ssh-harden` | sshd: только ключи, root только по ключу, X11/агенты выкл (с проверкой связи после) |
| `99-checks` | сводная диагностика: bbr, ipv6, порты, сервисы, серт, wireguard, ufw |

Все стадии идемпотентны — `./deploy.sh all` можно перезапускать.

## Быстрый старт

```bash
# 1. Доступ root@сервер по SSH: ключ или пароль — если только пароль,
#    деплой сам прольёт ключ (SSH_PUBKEY, дефолт ~/.ssh/id_ed25519.pub)
#    и дальше ходит только по ключу
./deploy.sh setup my-vps
$EDITOR private/my-vps/server.env  # вписать SERVER_HOST=<ip> и DOMAIN=<домен>

# 2. A-запись домена -> IP сервера (проверяется на preflight)

# 3. Деплой
VPN_SERVER=my-vps ./deploy.sh all
```

После `10-system-update` при необходимости ребута деплой сам остановится и
попросит повторить полный прогон с тем же профилем после перезагрузки.

Результат: панель `http://<ip>:<порт><базовый путь>`, инбаунды подняты, ссылки
первого клиента напечатаны.

## Профили серверов

Для каждого сервера запусти `./deploy.sh setup <имя>`. Команда работает локально, создаёт каталог для сервера и генерирует настройки панели. При запуске `deploy.sh` или утилит в `bin/` указывай профиль через `VPN_SERVER=<имя>`.

```text
private/
└── my-vps/
    ├── server.env
    └── wireguard/
        └── main.conf
```

`VPN_SERVER=my-vps bin/wg.sh save` экспортирует `main.conf` после стадии `75`. Другие клиентские профили WireGuard для этого сервера можно хранить в той же папке `wireguard/`. Весь `private/` игнорируется Git.

Деплой хранит скрипты и `server.env` в `/root/routekit-hideout/`.

## Клиенты

```bash
VPN_SERVER=my-vps bin/client.sh add masha --gb 50 --days 30 --ips 3
VPN_SERVER=my-vps bin/client.sh list
VPN_SERVER=my-vps bin/client.sh links masha
VPN_SERVER=my-vps bin/client.sh del masha
```

Подробности и приложения: [docs/CLIENTS.md](docs/CLIENTS.md).

## Утилиты

```bash
./deploy.sh list           # стадии
VPN_SERVER=my-vps ./deploy.sh 99-checks
VPN_SERVER=my-vps bin/panel-url.sh  # адрес панели и креды
VPN_SERVER=my-vps bin/backup.sh     # бэкап в ./backups/
VPN_SERVER=my-vps bin/wg.sh save    # клиентский конфиг в private/my-vps/wireguard/
```

Обслуживание, сертификаты, разбан: [docs/MAINTENANCE.md](docs/MAINTENANCE.md).
Технические детали установки (схемы API 3x-ui v3.11, грабли, идемпотентность):
[docs/DEPLOY_NOTES.md](docs/DEPLOY_NOTES.md) — прочитай перед деплоем на новый сервер.

## Требования

- чистая Ubuntu 20.04/22.04/24.04+ (amd64/arm64), root по SSH
  (выдан только пароль — не страшно: ключ прольётся при первом заходе)
- домен с A-записью на сервер (нужен для сертификата Hysteria2 и подписки;
  Reality работает и без него, но деплой рассчитан на домен)
- порты 80/TCP, 443/TCP+UDP свободны

## Безопасность

- В `server.env.example` есть шаблон с типовыми настройками. Адрес сервера и домен вписываются только в `private/<имя>/server.env`.
- Каталоги `private/` и `backups/` игнорируются Git. Локальный и удалённый `server.env` хранятся с правами 600.
- панель: случайный порт + длинный случайный базовый путь + логин-лимитер
  (5 ошибок → бан 15 мин); 2FA включается в настройках панели
- опционально `ADMIN_IP` в профиле сервера — панель и подписка открыты только твоему IP
