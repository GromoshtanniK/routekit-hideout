#!/usr/bin/env python3
"""Persistent AWG peers. Only export writes private material to stdout."""
import fcntl
import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
import time
from ipaddress import IPv4Network
from pathlib import Path

if __package__:
    from . import awg_params
    from . import peers as clients
else:
    import awg_params
    import peers as clients

ROOT = Path('/etc/routekit-awg')
STATE = ROOT / 'state.json'
AWG = '/usr/local/lib/routekit-awg/awg'


def awg(*args, data=None):
    return subprocess.check_output([AWG, *args], input=data, text=True).strip()


def keypair():
    key = awg('genkey')
    return dict(private=key, public=awg('pubkey', data=key + '\n'))


def initialize(host, port, subnet):
    net = IPv4Network(subnet)
    if not 16 <= net.prefixlen <= 29 or not any(
        net.subnet_of(IPv4Network(r)) for r in ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')
    ):
        sys.exit('AWG_SUBNET должен быть частной сетью /16…/29')
    if not re.fullmatch(r'[A-Za-z0-9._-]+', host) or not 1 <= int(port) <= 65535:
        sys.exit('Некорректный адрес или порт AWG')
    if STATE.exists():
        state = json.loads(STATE.read_text())
        if (state['port'], state['net']) != (port, subnet):
            sys.exit('Смена порта или сети установленного AWG требует миграции')
    else:
        routes = json.loads(subprocess.check_output(['ip', '-j', '-4', 'route']))
        for route in routes:
            dst = route.get('dst', 'default')
            if dst != 'default' and net.overlaps(IPv4Network(dst)):
                sys.exit('AWG_SUBNET пересекается с существующим маршрутом')
        headers = secrets.SystemRandom().sample(range(100, 4000), 4)
        params = awg_params.SHARED_DEFAULTS.copy()
        params.update({f'H{i}': f'{h*1000000}-{h*1000000+999999}' for i, h in enumerate(headers, 1)})
        params['HeaderProtectionKey'] = awg('genkey')
        state = dict(server=keypair(), port=port, net=subnet, peers={},
                     params=awg_params.render(params), server_options=awg_params.TIMERS,
                     client_defaults=awg_params.CLIENT_DEFAULTS)
    state['host'] = host
    save(state)


def save(state):
    tmp = STATE.with_suffix('.tmp')
    tmp.write_text(json.dumps(state) + '\n')
    tmp.replace(STATE)


def fields(text):
    return dict(line.split(' = ', 1) for line in text.splitlines())


def server_config(state):
    options = state.get('server_options', {}).copy()
    mtu = options.pop('MTU', '1280')
    return awg_params.merge(fields(state['params']), options), mtu


def apply_server(new, old):
    params, mtu = new
    previous, old_mtu = old
    if params != previous:
        # addconf leaves omitted settings intact. Explicitly clear removed overrides.
        patch = params.copy()
        for key in previous.keys() - params.keys():
            patch[key] = 'off' if key in awg_params.SIGNATURES else '0'
        awg('addconf', 'awg0', '/dev/stdin', data=f'[Interface]\n{awg_params.render(patch)}\n')
    if mtu != old_mtu:
        subprocess.check_call(['ip', 'link', 'set', 'awg0', 'mtu', mtu])


def configure(state, profile, *names):
    settings = awg_params.read_profile(profile)
    before = server_config(state)
    previous = state['params']
    # Preserve the initial random headers and key across profile changes.
    original = state.get('original_params', previous)
    state['params'] = awg_params.render({**fields(original), **settings.shared})
    if state['params'] != original:
        state['original_params'] = original
    else:
        state.pop('original_params', None)
    state['server_options'] = settings.server
    state['client_defaults'] = settings.defaults
    state['client_overrides'] = settings.clients
    state.pop('client_params', None)
    after = server_config(state)

    def persist(updated):
        try:
            apply_server(after, before)
            save(updated)
        except Exception:
            apply_server(before, after)
            raise

    clients.manage(state, 'defaults', names, 'awg0', awg, keypair, export, persist)
    if previous != state['params']:
        print('Общие параметры AWG изменены. Обнови конфиги на устройствах.', file=sys.stderr)


def start(state, net):
    params, mtu = server_config(state)
    for _ in range(100):
        if subprocess.run([AWG, 'show', 'awg0', 'public-key'],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(.1)
    conf = f"""[Interface]
PrivateKey = {state['server']['private']}
ListenPort = {state['port']}
{awg_params.render(params)}
"""
    for peer in state['peers'].values():
        conf += f"\n[Peer]\nPublicKey = {peer['public']}\nAllowedIPs = {peer['ip']}/32\n"
    awg('setconf', 'awg0', '/dev/stdin', data=conf)
    subprocess.check_call(['ip', 'addr', 'replace', f'{net[1]}/{net.prefixlen}', 'dev', 'awg0'])
    subprocess.check_call(['ip', 'link', 'set', 'awg0', 'mtu', mtu, 'up'])


def export(state, name):
    peer = state['peers'][name]
    defaults = state.get('client_defaults')
    if defaults is None:
        # Pre-profile state stored only the junk and signature lines.
        defaults = dict(DNS='1.1.1.1', MTU='1280', Jc='5', Jmin='40', Jmax='900',
                        AllowedIPs='0.0.0.0/0', PersistentKeepalive='25')
        defaults.update(fields(state.get('client_params', '')))
    overrides = state.get('client_overrides', {}).get(name, {})
    interface, routes = awg_params.client_config(fields(state['params']), defaults, overrides)
    if interface.get('I1') == 'auto':
        # Stable length per peer. AWG generates fresh random bytes at each handshake.
        digest = hashlib.sha256(peer['public'].encode('ascii')).digest()
        length = 384 + int.from_bytes(digest[:4], 'big') % (1200 - 384 + 1)
        interface['I1'] = f'<r {length}>'
    print(f"""[Interface]
PrivateKey = {peer['private']}
Address = {peer['ip']}/32
{awg_params.render(interface)}

[Peer]
PublicKey = {state['server']['public']}
Endpoint = {state['host']}:{state['port']}
{awg_params.render(routes)}""")


def main(action, *args):
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    with (ROOT / 'lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if action == 'init':
            return initialize(*args)
        if not STATE.exists():
            sys.exit('Сначала выполни стадию 76')
        state = json.loads(STATE.read_text())
        net = IPv4Network(state['net'])
        if action == 'start':
            return start(state, net)
        if action == 'configure':
            return configure(state, *args)
        if action == 'network':
            print(state['port'], net)
            return
        clients.manage(state, action, args, 'awg0', awg, keypair, export, save)


if __name__ == '__main__':
    main(*sys.argv[1:])
