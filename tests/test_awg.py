import base64
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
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

    def configure(self, text, *names):
        profile = awg.ROOT / 'server.env'
        profile.write_text(text)
        with redirect_stderr(io.StringIO()):
            self.assertEqual('', self.call('configure', profile, *names))

    def test_strong_defaults_on_first_install_and_migration(self):
        awg.STATE.unlink()
        with patch.object(awg.subprocess, 'check_output', return_value='[]'):
            self.call('init', 'example.org', '51821', '10.77.0.0/29')
        self.call('defaults', 'main')
        self.call('add', 'extra')
        initial = self.call('export', 'main')
        self.assertIn('S4 = 32', initial)
        self.assertIn('PersistentKeepalive = 17-25', initial)
        old = json.loads(awg.STATE.read_text())
        old['params'] = old['params'].replace(' = 32\n', ' = 16\n').replace('16-128', '0-64')
        old['client_defaults'] = {'Jc': '5', 'Jmin': '40', 'Jmax': '900',
                                  'DNS': '1.1.1.1', 'MTU': '1280', 'AllowedIPs': '0.0.0.0/0',
                                  'PersistentKeepalive': '25'}
        old.pop('server_options', None)
        awg.save(old)
        (awg.ROOT / 'awg-profiles.ini').write_text(
            '[profile mobile]\nDNS=9.9.9.9\n[client phone]\nProfile=mobile')
        self.configure('', 'main', 'phone')
        server = self.cmd.call_args.kwargs['data'].splitlines()
        for field in ('S1 = 32', 'S2 = 32', 'S3 = 32', 'S4 = 32', 'RandomTrailers = 1',
                      'ContentPaddingAddition = 16-128', 'RekeyTimeout = 4-7'):
            self.assertIn(field, server)
        self.assertNotIn('DisableCookies = 1', server)
        self.assertFalse(any(line.startswith(('Jc =', 'I1 =')) for line in server))
        self.call('add', 'later')
        for name in ('main', 'phone', 'extra', 'later'):
            conf = self.call('export', name)
            self.assertIn('Jc = 8\nJmin = 40\nJmax = 900', conf)
            self.assertRegex(conf, r'I1 = <r [0-9]+>')
            self.assertIn('RekeyAfterTime = 105-120', conf)
            self.assertIn('PersistentKeepalive = 17-25', conf)
            for field in server:
                if field.startswith(('H', 'S', 'RandomTrailers', 'ContentPaddingAddition')):
                    self.assertIn(field, conf.splitlines())
        self.assertIn('DNS = 9.9.9.9', self.call('export', 'phone'))
        self.assertEqual(initial, self.call('export', 'main'))
        current = json.loads(awg.STATE.read_text())
        self.assertEqual(old['server'], current['server'])
        for name, peer in old['peers'].items():
            self.assertEqual(peer, current['peers'][name])
        self.cmd.reset_mock()
        self.configure('', 'main', 'phone')
        self.cmd.assert_not_called()
        self.assertEqual(initial, self.call('export', 'main'))

    def test_client_only_changes_and_reset(self):
        self.configure('', 'main')
        original = self.call('export', 'main')
        self.assertIn('Jc = 8\nJmin = 40\nJmax = 900\n', original)
        self.cmd.reset_mock()
        self.configure("""AWG_CLIENTS=main
AWG_JC=6
AWG_JMIN = 24 # bytes
AWG_JMAX=72
AWG_I1=<b 0xaaff><r 15><t>
AWG_I5=<rd 2><rc 7>""", 'main')
        self.cmd.assert_not_called()
        self.call('add', 'extra')
        for name in ('main', 'extra'):
            conf = self.call('export', name)
            self.assertIn('Jc = 6\nJmin = 24\nJmax = 72\n', conf)
            self.assertIn('I1 = <b 0xaaff><r 15><t>', conf.splitlines())
            self.assertIn('I5 = <rd 2><rc 7>', conf.splitlines())
        self.configure('AWG_ENABLED=1\nAWG_PORT=51821\nAWG_SUBNET=10.77.0.0/29', 'main')
        self.assertEqual(original, self.call('export', 'main'))

    def test_shared_changes_live_restart_and_restore(self):
        awg.STATE.unlink()
        with patch.object(awg.subprocess, 'check_output', return_value='[]'):
            self.call('init', 'example.org', '51821', '10.77.0.0/29')
        self.call('add', 'extra')
        self.call('defaults', 'main')
        original = {name: self.call('export', name) for name in ('main', 'extra')}
        key = base64.b64encode(bytes(range(32))).decode()
        profile = f"""AWG_S1=24
AWG_S2=24
AWG_S3=24
AWG_S4=24
AWG_H1=10-20
AWG_H2=21
AWG_H3=30-40
AWG_H4=4000000000-4294967295
AWG_HEADER_PROTECTION_KEY={key}
AWG_RANDOM_TRAILERS=0
AWG_CONTENT_PADDING_ADDITION=8-50
AWG_I1=<r 20>
"""
        self.cmd.reset_mock()
        self.configure(profile, 'main')
        params = json.loads(awg.STATE.read_text())['params']
        self.assertEqual(self.cmd.call_args.args, ('addconf', 'awg0', '/dev/stdin'))
        self.assertIn(f'[Interface]\n{params}\n', self.cmd.call_args.kwargs['data'])
        self.assertIn('HeaderProtectionKey = ' + key, params)
        for field in ('S4 = 24', 'H1 = 10-20', 'H2 = 21'):
            self.assertIn(field, params.splitlines())
        self.assertIn('RandomTrailers = 0\nContentPaddingAddition = 8-50', params)
        self.assertNotIn('I1', params)
        self.assertNotIn('Jc', params)
        for name in original:
            self.assertIn(params, self.call('export', name))
        self.cmd.reset_mock()
        self.configure(profile, 'main')
        self.cmd.assert_not_called()
        with patch.object(awg.subprocess, 'run') as run, patch.object(awg.subprocess, 'check_call'):
            run.return_value.returncode = 0
            self.call('start')
        self.assertIn(params, self.cmd.call_args.kwargs['data'])
        self.configure('', 'main')
        for name, old in original.items():
            self.assertEqual(old, self.call('export', name))

    def test_invalid_profile_leaves_live_and_saved_state_unchanged(self):
        self.call('defaults', 'main')
        saved = awg.STATE.read_bytes()
        self.cmd.reset_mock()
        for bad in ('AWG_JMIN=901', 'AWG_JC=-1', 'AWG_JC=2\nAWG_JC=5',
                    'AWG_JMAX=99999', 'AWG_S1=11', 'AWG_S4=65535',
                    'AWG_H1=12', 'AWG_H1=10-20\nAWG_H2=20\nAWG_H3=21\nAWG_H4=22',
                    'AWG_RANDOM_TRAILERS=2', 'AWG_HEADER_PROTECTION_KEY=secret',
                    'AWG_CONTENT_PADDING_ADDITION=4-3', 'AWG_CONTENT_PADDING_ADDITION=65536',
                    'AWG_I1=<b 0xabc>', 'AWG_I2=<r 1400><rc 100>',
                    'AWG_I5=<t> [Peer]', 'AWG_I1=<r 1>\rPrivateKey = secret', 'AWG_I6=<t>'):
            with self.subTest(bad=bad):
                with self.assertRaises(SystemExit) as exc:
                    self.configure(bad, 'new')
                self.assertNotIn('secret', str(exc.exception))
        self.cmd.assert_not_called()
        self.assertEqual(saved, awg.STATE.read_bytes())

    def test_failed_configure_rolls_back_params_and_peers(self):
        self.call('defaults', 'main')
        saved = awg.STATE.read_bytes()
        for failure in ('apply', 'save'):
            self.cmd.reset_mock()

            def invoke(*args, **kwargs):
                if failure == 'apply' and 'RandomTrailers = 0' in kwargs.get('data', ''):
                    raise OSError
                return 'test'

            self.cmd.side_effect = invoke
            with patch.object(awg, 'save', side_effect=OSError) as save, self.assertRaises(OSError):
                self.configure('AWG_RANDOM_TRAILERS=0', 'new')
            self.assertEqual(save.called, failure == 'save')
            changes = [c for c in self.cmd.call_args_list if c.args[0] in ('set', 'addconf')]
            self.assertEqual(['set', 'set', 'addconf', 'addconf', 'set', 'set'],
                             [c.args[0] for c in changes])
            self.assertIn('RandomTrailers = 1', changes[3].kwargs['data'])
            self.assertEqual(saved, awg.STATE.read_bytes())

    def test_client_defaults_cover_timers_dns_routes_without_changing_server(self):
        self.configure('', 'main')
        previous = json.loads(awg.STATE.read_text())['params']
        self.cmd.reset_mock()
        self.configure("""AWG_DISABLE_COOKIES=0
AWG_REKEY_AFTER_TIME=100-115
AWG_REKEY_TIMEOUT=4-6
AWG_REJECT_AFTER_TIME=170-180
AWG_KEEPALIVE_TIMEOUT=8
AWG_MAX_HANDSHAKE_ATTEMPTS=14-18
AWG_PERSISTENT_KEEPALIVE=22-30
AWG_DNS=9.9.9.9,1.1.1.1
AWG_MTU=1320
AWG_ALLOWED_IPS=10.0.0.0/8, 192.0.2.0/24""", 'main')
        interface, peer = self.call('export', 'main').split('[Peer]')
        for field in ('DisableCookies = 0', 'RekeyAfterTime = 100-115', 'RekeyTimeout = 4-6',
                      'RejectAfterTime = 170-180', 'KeepaliveTimeout = 8', 'MaxHandshakeAttempts = 14-18',
                      'DNS = 9.9.9.9, 1.1.1.1', 'MTU = 1320'):
            self.assertIn(field, interface.splitlines())
        self.assertNotIn('PersistentKeepalive', interface)
        self.assertIn('PersistentKeepalive = 22-30', peer)
        self.assertIn('AllowedIPs = 10.0.0.0/8, 192.0.2.0/24', peer)
        self.assertEqual(previous, json.loads(awg.STATE.read_text())['params'])
        self.assertFalse(any(c.args[0] == 'addconf' for c in self.cmd.call_args_list))

    def test_named_profile_then_client_override_for_existing_and_future_clients(self):
        self.call('add', 'extra')
        self.configure('', 'phone', 'desk')
        old = self.call('export', 'phone')
        ini = awg.ROOT / 'awg-profiles.ini'
        ini.write_text("""[profile mobile]
Jc = 7
I1 = <r 40>
PersistentKeepalive = 20-30
ContentPaddingAddition = 3-9
MTU = 1300
[client phone]
Profile = mobile
MTU = 1310
I1 = off
[client extra]
Profile = mobile
[client later]
DNS = 9.9.9.9
PersistentKeepalive = 0
""")
        self.cmd.reset_mock()
        self.configure('AWG_JC=4\nAWG_I1=<t>', 'desk', 'phone')
        self.cmd.assert_not_called()
        phone = self.call('export', 'phone')
        self.assertIn('MTU = 1310', phone)
        self.assertNotIn('I1 =', phone)
        self.assertIn('Jc = 7', phone)
        self.assertIn('ContentPaddingAddition = 3-9', phone)
        self.assertIn('PersistentKeepalive = 20-30', phone)
        self.assertIn('Jc = 4', self.call('export', 'desk'))
        self.assertIn('I1 = <t>', self.call('export', 'desk'))
        self.assertIn('MTU = 1300', self.call('export', 'extra'))
        self.assertIn('I1 = <r 40>', self.call('export', 'extra'))
        self.assertNotIn('later', self.call('list'))
        self.call('add', 'later')
        self.assertIn('DNS = 9.9.9.9', self.call('export', 'later'))
        self.assertIn('PersistentKeepalive = 0', self.call('export', 'later'))
        ini.unlink()
        self.configure('', 'phone', 'desk')
        self.assertEqual(old, self.call('export', 'phone'))
        self.assertIn('DNS = 1.1.1.1', self.call('export', 'later'))

    def test_server_override_survives_start_and_resets_live_without_leaking_to_export(self):
        ini = awg.ROOT / 'awg-profiles.ini'
        ini.write_text("""[server]
MTU=1350
ContentPaddingAddition=12-20
DisableCookies=0
RekeyTimeout=6-8
Jc=3
Jmin=10
Jmax=30
I1=<t>
""")
        state = json.loads(awg.STATE.read_text())
        state['server']['private'] = 'sample'
        awg.save(state)
        with patch.object(awg.subprocess, 'check_call') as ip:
            self.configure('AWG_CONTENT_PADDING_ADDITION=8-50', 'main')
            self.assertIn(['ip', 'link', 'set', 'awg0', 'mtu', '1350'], [c.args[0] for c in ip.call_args_list])
            live = self.cmd.call_args.kwargs['data']
            self.assertIn('ContentPaddingAddition = 12-20', live)
            self.assertIn('RekeyTimeout = 6-8', live)
            self.assertNotIn('MTU', live)
            conf = self.call('export', 'main')
            self.assertIn('ContentPaddingAddition = 8-50', conf)
            self.assertIn('RekeyTimeout = 4-7', conf)
            self.assertNotIn('I1 = <t>', conf)
            self.assertIn('MTU = 1280', conf)
            with patch.object(awg.subprocess, 'run') as run:
                run.return_value.returncode = 0
                self.call('start')
            self.assertIn('RekeyTimeout = 6-8', self.cmd.call_args.kwargs['data'])
            self.assertIn('1350', ip.call_args.args[0])
            ini.unlink()
            self.configure('AWG_CONTENT_PADDING_ADDITION=8-50', 'main')
            reset = self.cmd.call_args.kwargs['data']
            for field in ('RekeyTimeout = 4-7', 'I1 = off', 'Jc = 0', 'ContentPaddingAddition = 8-50'):
                self.assertIn(field, reset)
            self.assertIn('1280', ip.call_args.args[0])

    def test_failed_save_restores_server_mtu_and_timer(self):
        self.configure('', 'main')
        before = awg.STATE.read_bytes()
        (awg.ROOT / 'awg-profiles.ini').write_text('[server]\nMTU=1400\nRekeyTimeout=8')
        with patch.object(awg.subprocess, 'check_call') as ip, patch.object(awg, 'save', side_effect=OSError):
            with self.assertRaises(OSError):
                self.configure('', 'main')
        self.assertEqual(['1400', '1280'], [c.args[0][-1] for c in ip.call_args_list])
        self.assertIn('RekeyTimeout = 4-7', self.cmd.call_args.kwargs['data'])
        self.assertEqual(before, awg.STATE.read_bytes())

    def test_server_junk_requires_nonempty_packets(self):
        (awg.ROOT / 'awg-profiles.ini').write_text('[server]\nJc=3')
        with self.assertRaises(SystemExit):
            self.configure('', 'main')

    def test_legacy_client_settings_survive_script_upgrade_before_configure(self):
        self.call('add', 'main')
        old = json.loads(awg.STATE.read_text())
        old['client_params'] = 'Jc = 6\nJmin = 15\nJmax = 80\nI1 = <t>'
        awg.save(old)
        self.assertIn(old['client_params'], self.call('export', 'main'))

    def test_invalid_profiles_fail_before_changing_peers(self):
        saved = awg.STATE.read_bytes()
        for bad in ('[profile bad]\nH1=12', '[client phone]\nProfile=missing',
                    '[client phone]\nHeaderProtectionKey=secret', '[client phone]\nMTU=1425',
                    '[client phone]\nDNS=example.com', '[client phone]\nAllowedIPs=10.1.1.1/8',
                    '[server]\nPersistentKeepalive=12', '[server]\nDisableCookies=yes',
                    '[server]\nI1=auto', '[profile m]\nI2=auto',
                    '[server]\nRekeyTimeout=0-5', '[server]\nMaxHandshakeAttempts=65536',
                    '[profile m]\nJmax=80\n[client phone]\nProfile=m\nJmin=90',
                    '[profile m]\nRekeyAfterTime=115-180\nRejectAfterTime=170-200',
                    '[client phone]\nJc=5\nJc=6', '[client phone]\n[client Phone]',
                    '[client ../x]\nJc=5', '[profile m]\nI1=<r 5>\n   PrivateKey=secret'):
            with self.subTest(bad=bad):
                (awg.ROOT / 'awg-profiles.ini').write_text(bad)
                with self.assertRaises(SystemExit) as exc:
                    self.configure('', 'phone')
                self.assertNotIn('secret', str(exc.exception))
        self.cmd.assert_not_called()
        self.assertEqual(saved, awg.STATE.read_bytes())

    def test_profile_and_custom_peers(self):
        self.call('add', 'laptop')
        custom = self.call('export', 'laptop')
        self.call('defaults', 'main', 'tablet')
        main = self.call('export', 'main')
        with patch.object(awg, 'keypair', side_effect=AssertionError):
            self.call('defaults', 'tablet', 'main')
            self.assertEqual(main, self.call('export', 'main'))
            self.assertEqual(custom, self.call('export', 'laptop'))
            with self.assertRaises(SystemExit):
                self.call('remove', 'main')
            self.call('defaults', 'main')
            with self.assertRaises(SystemExit):
                self.call('export', 'tablet')
            self.call('remove', 'laptop')
            self.call('defaults', 'main')
            self.assertNotIn('laptop', self.call('list'))

    def test_failed_default_sync_restores_live_peers(self):
        self.call('defaults', 'main')
        old = self.call('list')
        self.cmd.reset_mock()
        with patch.object(awg, 'save', side_effect=OSError):
            with self.assertRaises(OSError):
                self.call('defaults', 'phone')
        self.assertEqual(old, self.call('list'))
        updates = [c.args for c in self.cmd.call_args_list if c.args[0] == 'set']
        self.assertEqual([u[4] for u in updates], ['remove', 'allowed-ips', 'remove', 'allowed-ips'])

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
