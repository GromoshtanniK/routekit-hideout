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
| `70-inbounds` | локальный сайт на своём домене, **VLESS+Reality** (443/TCP), **Hysteria2** (443/UDP), первый клиент, TLS подписки |
| `75-wireguard` | отдельный **WireGuard**-сервер (`wireguard-tools`, `wg-quick@wg0`, вне панели), клиенты из `WG_CLIENTS` (по умолчанию один) с полным трафиком; правила — в стадии 50 |
| `76-amneziawg` | отдельный сервер AmneziaWG 3.1, в `all` только при `AWG_ENABLED=1` |
| `90-ssh-harden` | sshd: только ключи, root только по ключу, X11/агенты выкл (с проверкой связи после) |
| `99-checks` | сводная диагностика: bbr, ipv6, порты, сервисы, серт, HTTPS сайта, wireguard, ufw |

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

## Сайт на своём домене

На `https://<DOMAIN>/` открывается шуточный архив вымышленного Бюро внеземных связей.
Позывной и проверка «Я не человек» открывают игровое досье прямо в браузере.
Страница не запрашивает пароль, не отправляет и не сохраняет введённые данные.
Вся графика, шрифты и логика встроены в [scripts/index.html](scripts/index.html).
Панель 3x-ui доступна отдельно на своём порту и пути.

Публичный порт 443 остаётся у Xray. Запросы браузера обслуживает один сервер nginx.
Сайт использует два Unix-сокета и не требует сетевого порта для nginx.

| Запрос браузера | Соединение Xray с nginx | Где завершается TLS |
|---|---|---|
| HTTPS через Reality на TCP 443 | `/run/routekit-reality.sock` | nginx |
| HTTP/3 через Hysteria2 на UDP 443 | `/run/routekit-hy2.sock` | Xray |

Оба протокола используют домен и сертификат стадии 60. Порт 80 остаётся для ACME.

Для уже установленного сервера с рабочим сертификатом достаточно
`VPN_SERVER=my-vps ./deploy.sh 70`. Перед первым переходом сохрани резервную копию
базы в панели 3x-ui. Стадия обновляет существующие инбаунды
без замены ключей и клиентов. Переход с локального TCP на Unix-сокеты
при том же домене не требует изменений на устройствах.
**После смены SNI обнови подписки VLESS** или укажи домен вручную
([инструкция](docs/CLIENTS.md#особенности)).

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
- домен с A-записью на сервер для сайта, Reality, Hysteria2, панели и подписки
- порты 80/TCP и 443/TCP+UDP свободны

## Безопасность

- В `server.env.example` есть шаблон с типовыми настройками. Адрес сервера и домен вписываются только в `private/<имя>/server.env`.
- Каталоги `private/` и `backups/` игнорируются Git. Локальный и удалённый `server.env` хранятся с правами 600.
- панель: случайный порт + длинный случайный базовый путь + логин-лимитер
  (5 ошибок → бан 15 мин); 2FA включается в настройках панели
- опционально `ADMIN_IP` в профиле сервера — панель и подписка открыты только твоему IP

## AmneziaWG 3.1

На настроенном сервере с UFW и включённым IPv4 forwarding (стадии 50 и 75)
выполни из корня Hideout:

```bash
export VPN_SERVER=my-vps
./deploy.sh 76
bin/awg.sh add phone
bin/awg.sh add laptop
bin/awg.sh list
bin/awg.sh status
bin/awg.sh save phone
bin/awg.sh remove laptop
```

`add` создаёт клиента и сохраняет файл `private/<сервер>/amneziawg/<имя>.conf`
с правами 600. Повторный `add` сохраняет ключ и адрес. `save` повторяет экспорт.
Импортируй файл на одно устройство в клиент с поддержкой AWG 3.1.
Весь IPv4 идёт через туннель, DNS — 1.1.1.1. IPv6 не туннелируется.
`remove` отзывает доступ сразу. Локальные копии файла останутся на диске.
При повторном создании удалённого клиента ключ будет новым.

Стадия 76 собирает [amneziawg-go](https://github.com/amnezia-vpn/amneziawg-go/tree/v3.1.20261116)
и [awg](https://github.com/amnezia-vpn/amneziawg-tools/releases/tag/v3.1.20260812).
Нужны /dev/net/tun и доступ к GitHub, Go и репозиториям Ubuntu.
Сервис `routekit-awg` управляет интерфейсом `awg0` и NAT.
UFW получает правила без сброса. Во внешнем фаерволе нужен входящий UDP на
`AWG_PORT` (51821). Заранее выбери свободную `AWG_SUBNET` из частных сетей
с префиксом /16…/29. По умолчанию 10.77.0.0/16 даёт 65 533 адреса клиентов.
После установки смена сети и порта требует миграции.
Для включения стадии в `all` задай `AWG_ENABLED=1` в профиле.
Значение 0 пропускает стадию и оставляет установленный сервис работающим.

Храни резервную копию `/etc/routekit-awg/state.json` в защищённом месте.
В ней находятся ключи сервера и всех клиентов. При восстановлении верни файл
с правами 600 в каталог с правами 700 до выполнения стадии 76.
