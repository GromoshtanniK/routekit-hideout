#!/usr/bin/env python3
"""Persistent AWG peers. Only export writes private material to stdout."""
import fcntl
import json
import os
import re
import secrets
import subprocess
import sys
import time
from ipaddress import IPv4Network
from pathlib import Path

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
        params = ['S%d = 16' % i for i in range(1, 5)]
        params += [f'H{i} = {h*1000000}-{h*1000000+999999}' for i, h in enumerate(headers, 1)]
        params += ['HeaderProtectionKey = ' + awg('genkey'), 'RandomTrailers = 1',
                   'ContentPaddingAddition = 0-64']
        state = dict(server=keypair(), port=port, net=subnet, peers={}, params='\n'.join(params))
    state['host'] = host
    save(state)


def save(state):
    tmp = STATE.with_suffix('.tmp')
    tmp.write_text(json.dumps(state) + '\n')
    tmp.replace(STATE)


def allocate(net, peers):
    used = {peer['ip'] for peer in peers.values()}
    for ip in net.hosts():
        if ip != net[1] and str(ip) not in used:
            return str(ip)
    sys.exit('В AWG_SUBNET нет свободных адресов')


def start(state, net):
    for _ in range(100):
        if subprocess.run([AWG, 'show', 'awg0', 'public-key'],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(.1)
    conf = f"""[Interface]
PrivateKey = {state['server']['private']}
ListenPort = {state['port']}
{state['params']}
"""
    for peer in state['peers'].values():
        conf += f"\n[Peer]\nPublicKey = {peer['public']}\nAllowedIPs = {peer['ip']}/32\n"
    awg('setconf', 'awg0', '/dev/stdin', data=conf)
    subprocess.check_call(['ip', 'addr', 'replace', f'{net[1]}/{net.prefixlen}', 'dev', 'awg0'])
    subprocess.check_call(['ip', 'link', 'set', 'awg0', 'mtu', '1280', 'up'])


def export(state, peer):
    print(f"""[Interface]
PrivateKey = {peer['private']}
Address = {peer['ip']}/32
DNS = 1.1.1.1
MTU = 1280
Jc = 5
Jmin = 40
Jmax = 900
{state['params']}

[Peer]
PublicKey = {state['server']['public']}
Endpoint = {state['host']}:{state['port']}
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25""")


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
        peers = state['peers']
        net = IPv4Network(state['net'])
        if action == 'start':
            return start(state, net)
        if action == 'network':
            print(state['port'], net)
            return
        if action == 'status':
            times = dict(line.split() for line in awg('show', 'awg0', 'latest-handshakes').splitlines())
            print('Клиент  IP  Последнее рукопожатие (UTC)')
            for name, peer in peers.items():
                timestamp = int(times.get(peer['public'], 0))
                last = time.strftime('%F %T', time.gmtime(timestamp)) if timestamp else '—'
                print(name, peer['ip'], last)
            return
        if action == 'list':
            for name, peer in peers.items():
                print(name, peer['ip'])
            return
        if len(args) != 1 or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._@-]{0,62}', args[0]):
            sys.exit('Недопустимое имя клиента AWG')
        name = args[0]
        if action == 'add':
            new = name not in peers
            if new:
                if name.lower() in {n.lower() for n in peers}:
                    sys.exit('Имя уже используется с другим регистром')
                peers[name] = dict(ip=allocate(net, peers), **keypair())
            peer = peers[name]
            awg('set', 'awg0', 'peer', peer['public'], 'allowed-ips', peer['ip'] + '/32')
            try:
                save(state)
            except OSError:
                if new:
                    awg('set', 'awg0', 'peer', peer['public'], 'remove')
                raise
            print(name, peer['ip'])
        elif name not in peers:
            sys.exit('Нет такого клиента AWG')
        elif action == 'remove':
            peer = peers.pop(name)
            awg('set', 'awg0', 'peer', peer['public'], 'remove')
            save(state)
        elif action == 'export':
            export(state, peers[name])
        else:
            sys.exit('Неизвестная команда AWG')


if __name__ == '__main__':
    main(*sys.argv[1:])
