# Клиенты

## Что выдаёт сервер

Каждому клиенту доступны два протокола (одна учётка в обоих инбаундах):

| Протокол | Порт | Транспорт | Зачем |
|---|---|---|---|
| VLESS + Reality (XTLS-Vision) | 443/TCP | TCP | Общий порт с HTTPS своего сайта |
| Hysteria2 | 443/UDP | QUIC | Скорость на плохих сетях, устойчивость к потерям |

Плюс **подписка** — один URL, по которому клиент получает оба конфига и сам
обновляет их при изменениях:

```
https://<домен>:2096/<subPath>/<subId>
```

## WireGuard

Отдельный от панели сервер (стадия `75-wireguard`, `wg-quick@wg0`): UDP-порт
`WG_PORT`, клиенты в подсети `WG_SUBNET` из `server.env`. Список клиентов задаёт
`WG_CLIENTS` (через пробел; по умолчанию один `FIRST_CLIENT_EMAIL`), первый
клиент получает `<подсеть>.2`, второй `.3` и т.д. Конфиг — весь трафик
(`AllowedIPs = 0.0.0.0/0`), DNS `WG_CLIENT_DNS`.

```bash
VPN_SERVER=my-vps bin/wg.sh save             # private/my-vps/wireguard/main.conf для импорта
VPN_SERVER=my-vps bin/wg.sh save netis32     # конфиг клиента netis32
VPN_SERVER=my-vps bin/wg.sh qr               # QR-код для телефона
VPN_SERVER=my-vps bin/wg.sh qr netis32       # QR-код клиента netis32
VPN_SERVER=my-vps bin/wg.sh status           # состояние wg0 на сервере
```

Добавить клиента: впиши его имя в `WG_CLIENTS` в `private/<сервер>/server.env`,
прогони `VPN_SERVER=<сервер> ./deploy.sh 75-wireguard` и забери конфиг
`bin/wg.sh save <имя>`. Существующие ключи и адреса клиентов не меняются.

Конфиги содержат приватные ключи клиентов. Каталог `private/` игнорируется Git.
IPv6 в туннель не заводится — на серверах он отключён (стадия 20).

## Управление клиентами

```bash
bin/client.sh add masha                  # без лимитов
bin/client.sh add petya --gb 50 --days 30 --ips 3   # квота 50G, 30 дней, max 3 IP
bin/client.sh list                       # таблица: трафик, срок, состояние
bin/client.sh links masha                # выдать ссылки повторно
bin/client.sh del masha                  # удалить
```

То же самое умеет панель: `http://<ip>:<порт><базовый путь>` → Inbounds → клиенты.
IP-лимиты enforced через встроенный fail2ban панели (jail `3x-ipl`).

## Приложения

| Платформа | Приложение | Что вставлять |
|---|---|---|
| Windows | v2rayN, Hiddify, Nekoray | ссылку `vless://`/`hysteria2://` или URL подписки |
| macOS | Hiddify, V2RayXS, FoXray | то же |
| iOS | Shadowrocket, Streisand,loon/Stash | ссылку или подписку |
| Android | v2rayNG, Hiddify, NekoBox | ссылку или подписку |
| CLI | sing-box, official `hy2` client | ссылку/конфиг |

Практично: добавь в приложение **URL подписки** — при смене ключей/портов на
сервере клиент сам всё подтянет.

## Особенности

- **Reality** — SNI совпадает с `DOMAIN` из профиля. Если раньше использовался
  другой SNI, после стадии 70 обнови подписку или задай в клиенте `serverName`
  равным своему домену. Для отдельной ссылки подойдёт повторный импорт через
  `bin/client.sh links <имя>`. Параметры `pbk`, `sid` и UUID сохраняются.
- **Hysteria2**: сертификат Let's Encrypt на твой домен, `insecure` на клиенте
  не нужен.
- Время на клиентах должно быть точным — для Reality это критично.
