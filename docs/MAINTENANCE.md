# Обслуживание

Для локальных команд ниже выбери сервер с помощью `export VPN_SERVER=my-vps`. Его настройки находятся в `private/my-vps/server.env`.

## Обновления

```bash
# Система (security-обновления сами ставятся через unattended-upgrades)
ssh root@<server> 'apt update && apt full-upgrade -y'

# Панель и ядро xray
ssh root@<server> 'x-ui update'
```

## Бэкапы

`./deploy.sh 05` сохраняет панель в `private/<имя>/backups/<дата>.<id>.tar.gz`.
Это также происходит перед переустановкой, включая `all --fresh`. Поддерживается
стандартная SQLite в `/etc/x-ui/x-ui.db`. Нужны sqlite3 на сервере и sqlite3 с shasum
на локальной машине. Архив содержит данные клиентов и секреты, храни его
как приватный ключ. Удалять старые архивы нужно вручную.

Для восстановления выбери конкретный архив и передай его через SSH в закрытый
каталог на том же сервере. Сначала сохрани текущую базу отдельным запуском 05.
В пустом каталоге распакуй архив и выполни `sha256sum -c SHA256SUMS` и
`sqlite3 -readonly x-ui.db 'PRAGMA integrity_check;'` (ожидается `ok`).
Останови x-ui. Перенеси в отдельный каталог текущие `x-ui.db` и файлы
`x-ui.db-*` вместе с `node_token_key.json`, если они есть. Скопируй
проверенную базу и ключ из архива в `/etc/x-ui/` с правами 600.
Выполни обычный `./deploy.sh all` с тем же профилем, чтобы применить
актуальные настройки HTTPS и портов. Старые архивы не подхватываются автоматически.

Если прервалась стадия 60 и остался `/etc/x-ui.routekit-old`, проверь
обе копии базы перед повторной установкой. После восстановления убери
этот каталог из рабочего пути, удали временный файл
`/run/systemd/system/x-ui.service.d/routekit-install.conf`, если он остался,
и выполни `systemctl daemon-reload`.

### Отдельная копия файлов сервера

```bash
bin/backup.sh        # ./backups/<host>-<date>.tar.gz: БД панели, серты, конфиги
```

Восстановление: распаковать на сервере (заменой файлов) и `systemctl restart x-ui`.
Полный бэкап есть и в самой панели (Настройки → Backup/Restore, `x-ui` меню).

## Сертификат

- Файлы: `/root/cert/<домен>/{fullchain,privkey}.pem`
- Продление: автоматом через cron acme.sh (проверь `crontab -l`)
- Форс: `x-ui` → меню 20 (SSL Certificate Management)
- Истекает/истёк: `openssl x509 -enddate -noout -in /root/cert/<домен>/fullchain.pem`

## Диагностика

```bash
./deploy.sh 99-checks                              # общее состояние стека
ssh root@<server> 'x-ui status && x-ui log'        # панель
ssh root@<server> 'journalctl -u x-ui -n 50'       # журналы
ssh root@<server> 'fail2ban-client status sshd'    # брутфорс-баны
ssh root@<server> 'fail2ban-client status 3x-ipl'  # баны IP Limit панели
ssh root@<server> 'fail2ban-client set sshd unbanip <ip>'   # разбанить себя
bin/wg.sh status                                   # WireGuard: состояние wg0 и его правила в ufw
ssh root@<server> 'systemctl restart wg-quick@wg0'  # перезапустить туннель (конфиг не меняется)
```

## Если сайт не отвечает на TCP 443

В 3x-ui открой Inbounds и проверь переключатель `vless-reality`. Стадия 70
сохраняет выбор администратора и останавливается до изменений, если этот вход
выключен. Для сайта через Reality включи его в панели и повтори `./deploy.sh 70`.
Hysteria2 на UDP 443 работает независимо от VLESS. Оба пути для браузера
зависят от nginx. Стадия 99 отдельно проверяет содержимое страницы через
[оба Unix-сокета](../README.md#сайт-на-своём-домене) и через TCP-порт Reality.
Для проверки HTTP/3 снаружи см. [проверки сайта](DEPLOY_NOTES.md#vless--reality).

## Частые операции

- **Заменить страницу** — отредактируй `scripts/index.html` и запусти `./deploy.sh 65`.
  Стадия обновляет оба конфига nginx и копирует страницу в `/var/www/routekit`. Храни там только публичные данные.
  Проверь сайт снаружи через `curl -fsS "https://$DOMAIN/" | cmp - scripts/index.html`
  (подставь домен из профиля). Локальную проверку TLS и содержимого выполняет стадия 99.
- **Проверить обновление сертификата** — после записи файлов acme.sh служба
  `routekit-cert.path` запускает проверку и перечитывание настроек nginx.
  Диагностика на сервере — `journalctl -u routekit-cert.service -n 20`.
- **Сменить пароль панели**: обнови `server.env`, затем
  `ssh root@<server> 'x-ui setting -username <u> -password <p>' && systemctl restart x-ui`.
- **Публичный порт панели** — поменяй `PANEL_PORT` в профиле и выполни
  стадии 50 и 65. При смене внутреннего порта используй обычный `all`.
- **Включить 2FA панели**: Настройки → Security (рекомендую).
- **Сменить порт, подсеть или DNS WireGuard**: поменяй `WG_*` в `server.env`, прогони стадии
  75 и 50, затем `bin/wg.sh save` — конфиг клиента изменится, его нужно переимпортировать.
- **После ручного `ufw reload` или перезапуска ufw** NAT-правило WireGuard удваивается
  (безвредно): `./deploy.sh 50` убирает дубль.

## Откат хардена SSH

Если случайно потерял доступ: консоль хостера →

```bash
rm /etc/ssh/sshd_config.d/99-vpn-hardening.conf && systemctl reload ssh
```
