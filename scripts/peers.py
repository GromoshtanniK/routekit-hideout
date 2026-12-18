"""Client names, addresses and live updates shared by wg0 and awg0."""
import re
import sys
import time
from ipaddress import IPv4Network


def validate(name):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._@-]{0,62}', name) or '..' in name:
        sys.exit('Недопустимое имя клиента туннеля')


def allocate(net, peers):
    used = {peer['ip'] for peer in peers.values()}
    for ip in net.hosts():
        if ip != net[1] and str(ip) not in used:
            return str(ip)
    sys.exit('В подсети нет свободных адресов')


def ensure(state, name, keypair):
    validate(name)
    peers = state['peers']
    if name not in peers:
        if name.lower() in {n.lower() for n in peers}:
            sys.exit('Имя уже используется с другим регистром')
        address = allocate(IPv4Network(state['net']), peers)
        peers[name] = dict(ip=address, **keypair())


def defaults(state, names, keypair):
    """Only names previously managed by server.env can disappear on deploy."""
    if not names or len({n.lower() for n in names}) != len(names):
        sys.exit('Нужны уникальные имена клиентов туннеля')
    for name in names:
        validate(name)
    for name in set(state.get('defaults', [])) - set(names):
        state['peers'].pop(name, None)
    for name in names:
        ensure(state, name, keypair)
    state['defaults'] = list(names)


def manage(state, action, args, device, tool, keypair, export, save):
    peers = state['peers']
    if action == 'status':
        times = dict(line.split() for line in tool('show', device, 'latest-handshakes').splitlines())
        print('Клиент  IP  Последнее рукопожатие (UTC)')
        for name, peer in peers.items():
            stamp = int(times.get(peer['public'], 0))
            last = time.strftime('%F %T', time.gmtime(stamp)) if stamp else '—'
            print(name, peer['ip'], last)
        return
    if action == 'list':
        for name, peer in peers.items():
            print(name, peer['ip'])
        return
    before = peers.copy()
    if action == 'defaults':
        defaults(state, args, keypair)
        return apply(state, before, device, tool, save)
    if len(args) != 1 or action not in ('add', 'export', 'remove'):
        sys.exit('Ожидается add, export или remove и имя клиента')
    name = args[0]
    validate(name)
    if action == 'add':
        ensure(state, name, keypair)
        if name not in before:
            apply(state, before, device, tool, save)
        print(name, peers[name]['ip'])
        return
    if name not in peers:
        sys.exit('Нет такого клиента')
    if action == 'export':
        return export(state, name)
    if name in state.get('defaults', []):
        sys.exit('Клиент задан в server.env. Убери его из списка и повтори стадию туннеля.')
    del peers[name]
    apply(state, before, device, tool, save)


def apply(state, before, device, tool, save):
    """Apply peer changes under the caller's lock, reverting on failed persistence."""
    def set_peer(peer, remove):
        args = ('remove',) if remove else ('allowed-ips', peer['ip'] + '/32')
        tool('set', device, 'peer', peer['public'], *args)

    after = state['peers']
    undo = []
    try:
        for name in before.keys() - after.keys():
            set_peer(before[name], True)
            undo.append((before[name], False))
        for name in after.keys() - before.keys():
            set_peer(after[name], False)
            undo.append((after[name], True))
        save(state)
    except Exception:
        for peer, remove in reversed(undo):
            set_peer(peer, remove)
        raise
