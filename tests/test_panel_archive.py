import io
import json
import sqlite3
import tarfile
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from scripts import panel_archive as archive


class Snapshot(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.payload = self.root / 'snapshot.tar.gz'
        self.folder = self.root / 'extracted'
        self.folder.mkdir()
        arch = archive.ARCHES[archive.platform.machine()]
        self.xray = archive.APP + '/bin/xray-linux-' + arch
        for path in [archive.APP + '/x-ui', self.xray, archive.UNIT, archive.CLI,
                     archive.APP + '/bin/config.json', archive.DROPINS + '/sandbox.conf',
                     archive.DEFAULTS, archive.PROXY]:
            f = self.root / path
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text('sample')
            f.chmod(0o755)
        with sqlite3.connect(self.root / 'x-ui.db') as db:
            for table in ['users', 'clients', 'inbounds', 'settings']:
                db.execute(f'CREATE TABLE {table} (id INTEGER)')
        (self.root / 'node_token_key.json').write_text('{}')
        with patch.object(archive, 'ROOT', self.root), patch.object(archive, 'version', return_value='1.2.3'):
            with self.payload.open('w') as stream, redirect_stdout(stream):
                archive.pack(self.root, 'example.org')

    def test_roundtrip(self):
        with redirect_stderr(io.StringIO()):
            archive.verify(self.payload, self.folder, 'example.org', on_server=True)
        for f in [archive.CLI, archive.UNIT, archive.DEFAULTS, archive.PROXY,
                  self.xray, archive.DROPINS + '/sandbox.conf', 'node_token_key.json',
                  'x-ui.db', archive.APP + '/bin/config.json']:
            self.assertEqual((self.root / f).read_bytes(), (self.folder / f).read_bytes())
        self.assertEqual((self.folder / 'x-ui.db').stat().st_mode & 0o777, 0o600)
        self.assertTrue((self.folder / self.xray).stat().st_mode & 0o100)
        self.assertEqual(json.loads((self.folder / archive.META).read_text())['panel_version'], '1.2.3')

    def test_wrong_profile(self):
        with self.assertRaises(ValueError):
            archive.verify(self.payload, self.folder, 'other.example.org')

    def test_wrong_cpu(self):
        other = 'x86_64' if archive.ARCHES[archive.platform.machine()] == 'arm64' else 'aarch64'
        with patch.object(archive.platform, 'machine', return_value=other), self.assertRaises(ValueError):
            archive.verify(self.payload, self.folder, 'example.org', on_server=True)

    def test_truncated(self):
        self.payload.write_bytes(self.payload.read_bytes()[:-6])
        with self.assertRaises((EOFError, tarfile.TarError)):
            archive.verify(self.payload, self.folder, 'example.org')

    def test_edited_binary(self):
        tampered = self.root / 'edited.tar.gz'
        with tarfile.open(self.payload) as src, tarfile.open(tampered, 'w:gz') as dest:
            for entry in src:
                dest.addfile(entry, io.BytesIO(b'alter!') if entry.name == self.xray else src.extractfile(entry))
        with self.assertRaisesRegex(ValueError, 'контрольные суммы'):
            archive.verify(tampered, self.folder, 'example.org')

    def test_bad_entries(self):
        for name, kind in [(archive.APP + '/../../../outside', tarfile.REGTYPE),
                           (archive.APP + '/link', tarfile.SYMTYPE),
                           ('etc/passwd', tarfile.REGTYPE)]:
            entry = tarfile.TarInfo(name)
            entry.type = kind
            with tarfile.open(self.payload, 'w:gz') as dest:
                dest.addfile(entry)
            with self.assertRaises(ValueError):
                archive.verify(self.payload, self.folder, 'example.org')
        self.assertFalse(list(self.folder.iterdir()))
