import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from scripts import awg


class Peers(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        mock = patch.multiple(awg, ROOT=root, STATE=root / 'state.json')
        mock.start()
        self.addCleanup(mock.stop)
        awg.save(dict(server=dict(public='server'), peers={}, net='10.77.0.0/29',
                      host='example.org', port='51821', params='RandomTrailers = 1'))
        cmd = patch.object(awg, 'awg', return_value='test')
        self.cmd = cmd.start()
        self.addCleanup(cmd.stop)

    def call(self, *args):
        with redirect_stdout(io.StringIO()) as out:
            awg.main(*args)
        return out.getvalue()

    def test_repeated_add_and_export(self):
        self.call('add', 'phone')
        first = self.call('export', 'phone')
        self.assertIn('Address = 10.77.0.2/32', first)
        self.assertIn('RandomTrailers = 1', first)
        self.assertIn('Endpoint = example.org:51821', first)
        with patch.object(awg, 'keypair', side_effect=AssertionError):
            self.call('add', 'phone')
        self.assertEqual(first, self.call('export', 'phone'))
        self.assertEqual(0o600, awg.STATE.stat().st_mode & 0o777)

    def test_exhaustion_and_reuse(self):
        for name in 'abcde':
            self.call('add', name)
        with self.assertRaises(SystemExit):
            self.call('add', 'f')
        self.call('remove', 'b')
        self.call('add', 'f')
        peers = json.loads(awg.STATE.read_text())['peers']
        self.assertEqual('10.77.0.3', peers['f']['ip'])
        self.assertEqual('10.77.0.4', peers['c']['ip'])
        with self.assertRaises(SystemExit):
            self.call('export', 'b')

    def test_invalid_or_colliding_name(self):
        self.call('add', 'first')
        for name in ['../bad', 'x y', 'First', '-bad', 'x' * 64]:
            with self.assertRaises(SystemExit):
                self.call('add', name)

    def test_failed_live_update(self):
        self.cmd.side_effect = lambda *args, **kw: 'key' if args[0] != 'set' else self.fail_set()
        with self.assertRaises(OSError):
            self.call('add', 'new')
        self.assertEqual('', self.call('list'))

    def fail_set(self):
        raise OSError('set failed')
