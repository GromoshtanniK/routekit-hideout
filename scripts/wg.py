"""WireGuard clients. wg0.conf lists active peers and their assigned IPs."""
import fcntl
import os
import re
import subprocess
import sys
import tempfile
from ipaddress import IPv4Interface, IPv4Network
from pathlib import Path

if __package__:
    from . import peers as clients
else:
    import peers as clients

ROOT = Path('/etc/wireguard')


def wg(*args, data=None):
    return subprocess.check_output(['wg', *args], input=data, text=True).strip()


def keypair(private=None):
    key = private or wg('genkey')
    return dict(private=key, public=wg('pubkey', data=key + '\n'))


def write(path, content):
    if path.exists() and path.read_text() == content:
        return False
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(content)
            out.flush()
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)
    return True


def read_config():
    conf = ROOT / 'wg0.conf'
    if not conf.exists():
        key = ROOT / 'server.key'
        return dict(server=keypair(key.read_text().strip() if key.exists() else None),
                    peers={}, defaults=[])

    header, *blocks = conf.read_text().split('[Peer]')
    fields = dict(re.findall(r'^(?:# )?(\w+) = (.+)$', header, re.M))
    net = IPv4Interface(fields['Address']).network
    state = dict(server=keypair(fields['PrivateKey']), net=str(net), port=fields['ListenPort'],
                 host=fields.get('Endpoint'), dns=fields.get('DNS'), peers={}, defaults=[])
    for block in blocks:
        # Older files only had a name comment. Those peers came from WG_CLIENTS.
        match = re.fullmatch(r'# (cli: )?(\S+)\nPublicKey = (\S+)\nAllowedIPs = ([0-9.]+)/32', block.strip())
        if not match:
            sys.exit('Неизвестный формат клиента в wg0.conf. Файл сохранён без изменений.')
        custom, name, public, ip = match.groups()
        clients.validate(name)
        private = (ROOT / f'client-{name}.key').read_text().strip()
        if not private or name in state['peers']:
            sys.exit('Проверь имена и ключи клиентов WireGuard')
        state['peers'][name] = dict(private=private, public=public, ip=ip)
        if not custom:
            state['defaults'].append(name)
    return state


def client_conf(state, peer):
    return f"""[Interface]
PrivateKey = {peer['private']}
Address = {peer['ip']}/32
DNS = {state['dns']}

[Peer]
PublicKey = {state['server']['public']}
Endpoint = {state['host']}:{state['port']}
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
"""


def save(state):
    net = IPv4Network(state['net'])
    server = state['server']
    write(ROOT / 'server.key', server['private'] + '\n')
    write(ROOT / 'server.key.pub', server['public'] + '\n')
    config = f"""[Interface]
Address = {net[1]}/{net.prefixlen}
ListenPort = {state['port']}
PrivateKey = {server['private']}
# Endpoint = {state['host']}
# DNS = {state['dns']}
"""
    for name, peer in state['peers'].items():
        prefix = '' if name in state['defaults'] else 'cli: '
        config += f"""
[Peer]
# {prefix}{name}
PublicKey = {peer['public']}
AllowedIPs = {peer['ip']}/32
"""
        write(ROOT / f'client-{name}.key', peer['private'] + '\n')
        write(ROOT / f'client-{name}.key.pub', peer['public'] + '\n')
        write(ROOT / 'clients' / f'{name}.conf', client_conf(state, peer))
    return write(ROOT / 'wg0.conf', config)


def export(state, name):
    print(client_conf(state, state['peers'][name]), end='')


def main(action, *args):
    os.umask(0o077)
    if not ROOT.is_dir():
        sys.exit('Сначала выполни стадию 75')
    with (ROOT / '.routekit.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = read_config()
        before = state['peers'].copy()
        if action == 'init':
            host, port, subnet, dns, *names = args
            net = IPv4Network(subnet)
            if net.prefixlen != 24 or not re.fullmatch(r'[A-Za-z0-9.-]+', host):
                sys.exit('Проверь DOMAIN и WG_SUBNET (нужна сеть /24)')
            if state.get('net') and state['net'] != subnet:
                for peer in state['peers'].values():
                    peer['ip'] = str(net[int(peer['ip'].split('.')[-1])])
            state.update(host=host, port=port, net=subnet, dns=dns)
            clients.defaults(state, names, keypair)
            print('changed' if save(state) else 'unchanged')
        else:
            if not state.get('host'):
                sys.exit('Сначала выполни стадию 75')
            if action == 'defaults':
                sys.exit('Для настройки клиентов из профиля запусти стадию 75')
            clients.manage(state, action, args, 'wg0', wg, keypair, export, save)
        for name in before.keys() - state['peers'].keys():
            (ROOT / 'clients' / f'{name}.conf').unlink(missing_ok=True)
            (ROOT / f'client-{name}.key').unlink(missing_ok=True)
            (ROOT / f'client-{name}.key.pub').unlink(missing_ok=True)


if __name__ == '__main__':
    main(*sys.argv[1:])
