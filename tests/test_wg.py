import io
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

from scripts import wg


class WireGuard(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / 'clients').mkdir()
        self.keys = 0
        self.live = {}
        for attr, value in [('ROOT', self.root), ('wg', self.command)]:
            mock = patch.object(wg, attr, value)
            mock.start()
            self.addCleanup(mock.stop)

    def command(self, *args, data=None):
        if args[0] == 'genkey':
            self.keys += 1
            return f'key{self.keys}'
        if args[0] == 'pubkey':
            return 'pub' + data.strip()
        if args[:3] == ('set', 'wg0', 'peer'):
            if args[4] == 'remove':
                self.live.pop(args[3])
            else:
                self.live[args[3]] = args[5]
            return ''
        self.fail('unexpected wg command')

    def call(self, *args):
        with redirect_stdout(io.StringIO()) as out:
            wg.main(*args)
        return out.getvalue()

    def deploy(self, *names):
        return self.call('init', 'example.org', '51820', '10.13.13.0/24', '8.8.8.8', *names)

    def test_existing_keys_and_address(self):
        (self.root / 'wg0.conf').write_text(
            '[Interface]\nAddress = 10.13.13.1/24\nListenPort = 51820\nPrivateKey = server\n'
            '\n[Peer]\n# main\nPublicKey = pubold\nAllowedIPs = 10.13.13.2/32\n')
        (self.root / 'client-main.key').write_text('old\n')
        self.deploy('main')
        self.assertEqual(self.keys, 0)
        self.assertIn('PrivateKey = old\nAddress = 10.13.13.2/32', self.call('export', 'main'))
        self.assertEqual('unchanged\n', self.deploy('main'))

    def test_defaults_and_manual_clients(self):
        self.deploy('main', 'tablet')
        main = self.call('export', 'main')
        self.call('add', 'phone')
        phone = self.call('export', 'phone')
        self.call('add', 'phone')
        self.assertEqual(4, self.keys)
        self.assertEqual('unchanged\n', self.deploy('tablet', 'main'))
        self.deploy('new', 'main')
        self.assertEqual(phone, self.call('export', 'phone'))
        self.assertEqual(main, self.call('export', 'main'))
        self.assertEqual((self.root / 'clients/phone.conf').read_text(), phone)
        self.assertEqual((self.root / 'clients/phone.conf').stat().st_mode & 0o777, 0o600)
        self.assertFalse((self.root / 'clients/tablet.conf').exists())
        self.assertIn('new 10.13.13.3', self.call('list'))
        with self.assertRaises(SystemExit):
            self.call('remove', 'main')
        self.call('remove', 'phone')
        self.assertFalse(self.live)
        self.deploy('new', 'main')
        with self.assertRaises(SystemExit):
            self.call('export', 'phone')
        self.call('add', 'phone')
        self.assertNotEqual(phone, self.call('export', 'phone'))

    def test_failed_write_rolls_back_peer(self):
        self.deploy('main')
        with patch.object(wg, 'save', side_effect=OSError):
            with self.assertRaises(OSError):
                self.call('add', 'phone')
        self.assertFalse(self.live)
        self.assertNotIn('phone', self.call('list'))

    def test_bad_name_does_not_change_config(self):
        self.deploy('main')
        before = (self.root / 'wg0.conf').read_bytes()
        for names in [('bad/name',), ('same', 'SAME')]:
            with self.assertRaises(SystemExit):
                self.deploy(*names)
        self.assertEqual(before, (self.root / 'wg0.conf').read_bytes())
