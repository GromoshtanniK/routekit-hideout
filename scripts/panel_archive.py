"""Create and verify a single, self-contained 3x-ui snapshot format."""
import datetime
import gzip
import hashlib
import json
import os
import platform
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path('/')
# Fixed relative paths, never taken from the archive metadata.
APP = 'usr/local/x-ui'
CLI = 'usr/bin/x-ui'
UNIT = 'etc/systemd/system/x-ui.service'
DROPINS = UNIT + '.d'
DEFAULTS = 'etc/default/x-ui'
PROXY = 'etc/nginx/conf.d/routekit-panel.conf'
SITE = 'etc/nginx/conf.d/routekit.conf'
TREES = (APP, DROPINS)
FILES = (CLI, UNIT, DEFAULTS, PROXY, SITE)
DATA = ('x-ui.db', 'node_token_key.json', 'install-result.env')
META = 'metadata.json'
HASHES = 'SHA256SUMS'
ARCHES = {'x86_64': 'amd64', 'aarch64': 'arm64', 'arm64': 'arm64'}
VERSION = r'v?[0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.+_-]*'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def version(executable, flag):
    output = subprocess.check_output([str(executable), flag], timeout=15, stderr=subprocess.STDOUT)
    match = re.search(rb'\b[0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.+_-]*', output)
    require(match, 'не удалось определить версию ' + executable.name)
    return match[0].decode('ascii')


def checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as src:
        for chunk in iter(lambda: src.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def allowed(name):
    return (name in (*DATA, *FILES, META, HASHES)
            or any(name.startswith(tree + '/') for tree in TREES))


def check_path(name):
    require(allowed(name) and all(part not in ('', '.', '..') for part in name.split('/'))
            and not any(c in name for c in ('\\', '\r', '\n')), 'недопустимый путь в снимке')


def pack(folder, domain):
    arch = ARCHES[platform.machine()]
    xray = APP + '/bin/xray-linux-' + arch
    sources = {}
    for name in DATA:
        if (folder / name).exists():
            sources[name] = folder / name
    for name in FILES + TREES:
        path = ROOT / name
        require(not path.is_symlink(), 'ссылка вместо файла панели')
        if name in TREES and path.is_dir():
            for child in path.rglob('*'):
                require(not child.is_symlink(), 'ссылки в каталоге панели не поддерживаются')
                if not child.is_dir():
                    sources[child.relative_to(ROOT).as_posix()] = child
        elif path.exists():
            sources[name] = path

    meta = dict(format=1, created_utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                arch=arch, domain=domain, panel_version=version(ROOT / APP / 'x-ui', '-v'),
                xray_version=version(ROOT / xray, 'version'))
    (folder / META).write_text(json.dumps(meta, indent=2) + '\n')
    sources[META] = folder / META
    for name, path in sources.items():
        check_path(name)
        require(path.is_file() and not path.is_symlink(), 'необычный файл панели')
    # The checksum pass and archive pass must agree. Verification detects concurrent edits.
    (folder / HASHES).write_text(''.join(f'{checksum(sources[n])}  {n}\n' for n in sorted(sources)))
    with gzip.GzipFile(fileobj=sys.stdout.buffer, mode='wb', compresslevel=1) as gz:
        with tarfile.open(fileobj=gz, mode='w|', dereference=True) as tar:
            tar.add(folder / HASHES, arcname=HASHES)
            for name, path in sorted(sources.items()):
                tar.add(path, arcname=name, recursive=False)


def verify(archive, folder, domain, on_server=False):
    # Extract regular files only, into a new private directory. Never use extractall.
    seen = set()
    total = 0
    with gzip.open(archive, 'rb') as gz:
        with tarfile.open(fileobj=gz, mode='r|') as tar:
            for entry in tar:
                name = entry.name
                check_path(name)
                total += entry.size
                require(entry.isfile() and name not in seen and len(seen) < 10000
                        and 0 <= entry.size and total <= 8 * 1024**3, 'неверный состав снимка')
                seen.add(name)
                path = folder / name
                path.parent.mkdir(parents=True, exist_ok=True)
                with path.open('xb') as out:
                    shutil.copyfileobj(tar.extractfile(entry), out)
                path.chmod(0o600 if name in DATA else entry.mode & 0o755)
        # Force gzip CRC verification even after the tar end marker.
        require(not gz.read(1 << 20).strip(b'\0') and not gz.read(1), 'лишние данные в архиве')
    required = {HASHES, META, APP + '/x-ui', UNIT, CLI, 'x-ui.db'}
    require(required <= seen, 'нужен полный снимок панели с версиями и бинарниками')
    expected = ''.join(f'{checksum(folder / n)}  {n}\n' for n in sorted(seen - {HASHES}))
    require((folder / HASHES).read_bytes() == expected.encode(), 'контрольные суммы не совпали')
    meta = json.loads((folder / META).read_text())
    require(meta['format'] == 1 and meta['arch'] in ARCHES.values() and meta['domain'] == domain,
            'неверный формат снимка, архитектура или домен')
    if on_server:
        require(meta['arch'] == ARCHES[platform.machine()], 'архитектура снимка не совпадает с сервером')
    datetime.datetime.fromisoformat(meta['created_utc'])
    for key in ('panel_version', 'xray_version'):
        require(re.fullmatch(VERSION, meta[key]), 'некорректная версия в снимке')
    xray = APP + '/bin/xray-linux-' + meta['arch']
    for name in (APP + '/x-ui', CLI, xray):
        require(name in seen and (folder / name).stat().st_mode & 0o100, 'нет исполняемого файла')
    for name in required | {xray} | ({'node_token_key.json'} & seen):
        require((folder / name).stat().st_size, 'пустой обязательный файл')
    with sqlite3.connect((folder / 'x-ui.db').resolve().as_uri() + '?mode=ro', uri=True) as db:
        db.execute('PRAGMA trusted_schema=OFF')
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)], 'база повреждена')
        for table in ('users', 'clients', 'inbounds', 'settings'):
            db.execute(f'SELECT 1 FROM {table} LIMIT 0')
    print('3x-ui {panel_version}, Xray {xray_version}, {arch}, {created_utc}'.format(**meta),
          file=sys.stderr)


def transfer(folder, restoring):
    # All destinations are constants. Never replace /etc/x-ui as a whole.
    entries = [(p, p) for p in FILES + TREES]
    entries.extend(('etc/x-ui/' + p, p) for p in DATA + ('x-ui.db-wal', 'x-ui.db-shm', 'x-ui.db-journal'))
    for live, saved in entries:
        src, dst = ROOT / live, folder / saved
        if restoring:
            src, dst = dst, src
        require(not src.is_symlink() and not dst.is_symlink(), 'недопустимая ссылка в установке')
        if not src.exists() and not dst.exists():
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        if live in TREES:
            # Replace the entire tree so a failed upgrade cannot leave mixed binaries.
            with tempfile.TemporaryDirectory(dir=dst.parent) as tmp:
                new = Path(tmp) / 'new'
                if src.exists():
                    shutil.copytree(src, new, symlinks=True)
                if dst.exists():
                    dst.rename(Path(tmp) / 'previous')
                if new.exists():
                    new.rename(dst)
        elif src.is_file():
            with tempfile.TemporaryDirectory(dir=dst.parent) as tmp:
                new = Path(tmp) / 'new'
                shutil.copy2(src, new)
                new.replace(dst)
        elif not src.exists():
            dst.unlink()
        else:
            raise ValueError('ожидался обычный файл')
    if not restoring:
        (folder / '.complete').touch()


def main(action, *args):
    os.umask(0o077)
    if action == 'pack':
        pack(Path.cwd(), *args)
    elif action == 'capture':
        transfer(Path(args[0]), False)
    elif action == 'apply':
        folder = Path(args[0])
        require((folder / '.complete').is_file(), 'снимок не завершён')
        transfer(folder, True)
    elif action == 'unpack':
        folder = Path(args[1])
        folder.mkdir(mode=0o700)
        verify(args[0], folder, args[2], on_server=True)
        (folder / '.complete').touch()
    elif action == 'verify':
        with tempfile.TemporaryDirectory() as tmp:
            verify(args[0], Path(tmp), args[1])
    else:
        sys.exit('Неизвестная команда снимка')


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except (OSError, EOFError, ValueError, TypeError, KeyError, sqlite3.Error,
            subprocess.SubprocessError, tarfile.TarError) as error:
        sys.exit('Ошибка снимка 3x-ui: ' + str(error))
