"""Read the same AWG overrides locally and on the server, without shell expansion."""
import base64
import re
import sys
from dataclasses import dataclass
from ipaddress import IPv4Address, IPv4Network
from pathlib import Path

JUNK = {'Jc': '8', 'Jmin': '40', 'Jmax': '900'}
SIGNATURES = ('I1', 'I2', 'I3', 'I4', 'I5')
HEADERS = ('H1', 'H2', 'H3', 'H4')
# Handshake sizes, then transport overhead plus the tunnel MTU.
PACKET_SIZES = dict(S1=148, S2=92, S3=64, S4=32 + 1280)
FIELDS = {'AWG_' + k.upper(): k for k in (*JUNK, *SIGNATURES, *HEADERS, *PACKET_SIZES)}
FIELDS.update(AWG_RANDOM_TRAILERS='RandomTrailers',
              AWG_CONTENT_PADDING_ADDITION='ContentPaddingAddition',
              AWG_HEADER_PROTECTION_KEY='HeaderProtectionKey',
              AWG_DISABLE_COOKIES='DisableCookies',
              AWG_REKEY_AFTER_TIME='RekeyAfterTime', AWG_REKEY_TIMEOUT='RekeyTimeout',
              AWG_REJECT_AFTER_TIME='RejectAfterTime', AWG_KEEPALIVE_TIMEOUT='KeepaliveTimeout',
              AWG_MAX_HANDSHAKE_ATTEMPTS='MaxHandshakeAttempts',
              AWG_PERSISTENT_KEEPALIVE='PersistentKeepalive',
              AWG_MTU='MTU', AWG_DNS='DNS', AWG_ALLOWED_IPS='AllowedIPs')
SHARED = {*HEADERS, *PACKET_SIZES, 'HeaderProtectionKey', 'RandomTrailers'}
CLIENT_ONLY = {'DNS', 'AllowedIPs', 'PersistentKeepalive'}
# Shared fields are applied on every deployment, including existing installations.
# Keep S1..S4 uniform with trailers. With MTU 1280 the IPv4 budget is
# 1280 + 32 (transport) + 32 (S4) + 128 (padding) + 28 (UDP/IP) = 1500.
SHARED_DEFAULTS = dict(S1='32', S2='32', S3='32', S4='32',
                       RandomTrailers='1', ContentPaddingAddition='16-128')
TIMERS = dict(RekeyAfterTime='105-120', RekeyTimeout='4-7', RejectAfterTime='165-180',
              KeepaliveTimeout='8-14', MaxHandshakeAttempts='16-20')
CLIENT_DEFAULTS = dict(DNS='1.1.1.1', MTU='1280', **JUNK, I1='auto', **TIMERS,
                       AllowedIPs='0.0.0.0/0', PersistentKeepalive='17-25')
PROFILES = 'awg-profiles.ini'

# UDP payload budget for a 1500-byte IPv4 path.
MAX_PACKET = 1500 - 20 - 8
TAG = re.compile(r'<(?:t|b +0x((?:[0-9a-fA-F]{2})+)|r[cd]? +([0-9]{1,5}))> *')


def render(fields):
    return '\n'.join(f'{key} = {value}' for key, value in fields.items())


def number(name, value, low, high):
    if not re.fullmatch('[0-9]{1,10}', value) or not low <= int(value) <= high:
        sys.exit(f'{name}: нужно целое число от {low} до {high}')
    return int(value)


def interval(name, value, maximum):
    left, sep, right = value.partition('-')
    lo = number(name, left, 0, maximum)
    return lo, number(name, right, lo, maximum) if sep else lo


def check_signature(name, value):
    pos = size = 0
    while pos < len(value):
        tag = TAG.match(value, pos)
        if not tag:
            sys.exit(f'{name}: ожидаются теги <b 0x…>, <r N>, <rc N>, <rd N> или <t>')
        data, count = tag.groups()
        if data:
            size += len(data) // 2
        elif count:
            size += number(name, count, 1, MAX_PACKET)
        else:
            size += 4
        pos = tag.end()
    if not 1 <= size <= MAX_PACKET:
        sys.exit(f'{name}: размер пакета должен быть от 1 до {MAX_PACKET} байт')


def overrides(path):
    seen = set()
    for lineno, line in enumerate(Path(path).read_bytes().decode('utf-8').split('\n'), 1):
        name, sep, value = line.partition('#')[0].partition('=')
        name, value = name.strip(), value.strip()
        if not name.startswith('AWG_') or name in ('AWG_PORT', 'AWG_SUBNET', 'AWG_CLIENTS', 'AWG_ENABLED'):
            continue
        if name not in FIELDS or not sep:
            sys.exit(f'server.env, строка {lineno}: неизвестный параметр AWG или пропущен знак =')
        if name in seen:
            sys.exit(f'{name}: повтор параметра в server.env')
        seen.add(name)
        yield name, FIELDS[name], value


def sections(path):
    """Strict single-line INI subset. Never include a raw input line in errors."""
    if path.is_symlink() or (path.exists() and not path.is_file()):
        sys.exit(f'{PROFILES}: нужен обычный файл без симлинков')
    if not path.exists():
        return {}
    result = {}
    seen = set()
    fields = None
    for lineno, line in enumerate(path.read_bytes().decode('utf-8').split('\n'), 1):
        line = line.partition('#')[0].strip()
        if not line:
            continue
        location = f'{PROFILES}, строка {lineno}'
        if line.startswith('['):
            if not re.fullmatch(r'\[(server|(?:profile|client) [A-Za-z0-9][A-Za-z0-9._@-]{0,62})\]', line) or '..' in line:
                sys.exit(f'{location}: неверное имя секции')
            section = line[1:-1]
            if section.lower() in seen:
                sys.exit(f'{location}: повтор секции')
            seen.add(section.lower())
            fields = result[section] = {}
            continue
        key, sep, value = line.partition('=')
        key = key.strip()
        if fields is None or not sep or key in fields:
            sys.exit(f'{location}: нужна секция и уникальные параметры вида Key = value')
        if key == 'Profile' and section.startswith('client '):
            fields[key] = value.strip()
            continue
        if key in SHARED or key not in FIELDS.values() or (section == 'server' and key in CLIENT_ONLY):
            sys.exit(f'{location}: недопустимый параметр для секции {section}')
        if section == 'server' and key == 'I1' and value.strip() == 'auto':
            sys.exit(f'{location}: автоматическая длина I1 доступна только клиентам')
        fields[key] = normalize(key, value.strip(), location)
    return result


def normalize(key, value, location):
    name = f'{location} ({key})'
    if key in JUNK:
        return str(number(name, value, 0, 65535 if key == 'Jc' else MAX_PACKET))
    if key in SIGNATURES:
        if key == 'I1' and value == 'auto':
            return value
        if value != 'off':
            check_signature(name, value)
        return value
    if key in PACKET_SIZES:
        return str(number(name, value, 12, MAX_PACKET - PACKET_SIZES[key]))
    if key in ('RandomTrailers', 'DisableCookies'):
        return str(number(name, value, 0, 1))
    if key == 'HeaderProtectionKey':
        if not re.fullmatch('[A-Za-z0-9+/]{43}=', value):
            sys.exit(f'{name}: нужен ключ из awg genkey')
        raw = base64.b64decode(value)
        if not any(raw) or base64.b64encode(raw).decode() != value:
            sys.exit(f'{name}: нужен ключ из awg genkey')
        return value
    if key == 'MTU':
        return str(number(name, value, 576, MAX_PACKET - 32))
    if key in ('DNS', 'AllowedIPs'):
        parts = [part.strip() for part in value.split(',')]
        try:
            if key == 'DNS':
                return ', '.join(str(IPv4Address(part)) for part in parts)
            if all(re.fullmatch(r'[0-9.]+/[0-9]{1,2}', part) for part in parts):
                return ', '.join(str(IPv4Network(part)) for part in parts)
        except ValueError:
            pass
        sys.exit(f'{name}: ожидаются IPv4-адреса для DNS или IPv4-сети в формате CIDR для AllowedIPs')
    lo, hi = interval(name, value, 2**32 - 1 if key in HEADERS else 65535)
    if key not in HEADERS and key != 'ContentPaddingAddition' and lo == 0:
        if key != 'PersistentKeepalive' or hi != 0:
            sys.exit(f'{name}: ожидается положительное число или диапазон')
    return str(lo) if lo == hi else f'{lo}-{hi}'


def validate(fields, s4, location):
    if int(fields.get('Jmin', 0)) > int(fields.get('Jmax', 0)):
        sys.exit(f'{location}: AWG_JMIN не должен превышать AWG_JMAX')
    if int(fields.get('MTU', 1280)) + 32 + s4 > MAX_PACKET:
        sys.exit(f'{location}: сумма MTU и S4 превышает {MAX_PACKET - 32}')
    rekey = int(fields['RekeyAfterTime'].split('-')[-1])
    reject = int(fields['RejectAfterTime'].split('-')[0])
    if rekey >= reject:
        sys.exit(f'{location}: максимум RekeyAfterTime должен быть меньше минимума RejectAfterTime')


@dataclass
class Settings:
    shared: dict
    server: dict
    defaults: dict
    clients: dict
    assignments: dict


def read_profile(path):
    shared = SHARED_DEFAULTS.copy()
    defaults = CLIENT_DEFAULTS.copy()
    for name, key, value in overrides(path):
        target = shared if key in SHARED or key == 'ContentPaddingAddition' else defaults
        target[key] = normalize(key, value, name)
    headers = sorted(interval(key, shared[key], 2**32 - 1) for key in HEADERS if key in shared)
    if headers:
        if len(headers) != len(HEADERS):
            sys.exit('Задай все четыре диапазона AWG_H1…AWG_H4')
        if any(a[1] >= b[0] for a, b in zip(headers, headers[1:])):
            sys.exit('Диапазоны AWG_H1…AWG_H4 не должны пересекаться')

    s4 = int(shared['S4'])
    validate(defaults, s4, 'server.env')
    groups = sections(Path(path).with_name(PROFILES))
    server = {**TIMERS, **groups.get('server', {})}
    validate(server, s4, '[server]')
    if int(server.get('Jc', 0)) and not int(server.get('Jmin', 0)):
        sys.exit('[server]: для Jc > 0 задай положительные Jmin и Jmax')
    clients = {}
    assignments = {}
    for section, fields in groups.items():
        kind, _, name = section.partition(' ')
        if kind == 'profile':
            validate({**defaults, **fields}, s4, section)
        elif kind == 'client':
            override = fields.copy()
            base = {}
            if 'Profile' in override:
                assignments[name] = override.pop('Profile')
                ref = 'profile ' + assignments[name]
                if ref not in groups:
                    sys.exit(f'{section}: неизвестный Profile')
                base = groups[ref]
            clients[name] = {**base, **override}
            validate({**defaults, **clients[name]}, s4, section)
    return Settings(shared, server, defaults, clients, assignments)


def merge(base, overrides):
    return {k: v for k, v in {**base, **overrides}.items() if v != 'off'}


def client_config(shared, defaults, overrides):
    interface = merge({**defaults, **shared}, overrides)
    peer = {key: interface.pop(key) for key in ('AllowedIPs', 'PersistentKeepalive')}
    return interface, peer


def preview(settings, name):
    common = settings.shared.copy()
    common.pop('HeaderProtectionKey', None)
    server = merge({'MTU': '1280', **common}, settings.server)
    interface, peer = client_config(common, settings.defaults, settings.clients.get(name, {}))
    print('Локальный предпросмотр без ключей. Автоматические H1…H4 хранятся на сервере.')
    print(f"Клиент {name}, профиль {settings.assignments.get(name, 'по умолчанию')}")
    for label, values in [('server', server), ('Interface', interface), ('Peer', peer)]:
        print(f'\n[{label}]')
        print(render({k: '…' if k in SIGNATURES and v != 'auto' else v for k, v in values.items()}))


if __name__ == '__main__':
    settings = read_profile(sys.argv[1])
    if settings.server.get('DisableCookies') == '1':
        print('Внимание: DisableCookies = 1 отключает защиту сервера от перегрузки рукопожатиями.',
              file=sys.stderr)
    if len(sys.argv) > 2:
        preview(settings, sys.argv[2])
