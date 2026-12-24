"""Deterministic parsing, presence, bounds, redaction and rendering checks."""
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import dashboard as d
from rich.console import Console


class DashboardTests(unittest.TestCase):
    def setUp(self):
        self.cfg = d.config_load()
        self.cfg['presence']['alpha'] = 1
        self.state = d.State(self.cfg, demo=True)

    def send(self, room='office', rssi=-65, now=100, device='test:phone', **extra):
        return self.state.ingest(f'espresense/devices/{device}/{room}',
                                 json.dumps({'id': device, 'rssi': rssi, 'distance': 2.5, **extra}).encode(), now=now)

    def test_actual_payload(self):
        self.assertTrue(self.send(name='Phone', rawRssi=-67, rssiVar=1.4, **{'rssi@1m': -59, 'int': 1020, 'mac': 'aabbccddeeff', 'var': 0.4}))
        dev = self.state.devices['test:phone']
        self.assertEqual((dev.name, dev.room, dev.rooms['office'].distance), ('Phone', 'office', 2.5))

    def test_topic_authoritative(self):
        self.state.ingest('espresense/devices/topic-id/office', b'{"id":"different","rssi":-60}')
        self.assertIn('topic-id', self.state.devices)

    def test_malformed(self):
        for raw in [b'{', b'[]', b'null', b'{}', b'{"rssi":true}', b'{"rssi":"-55"}',
                    b'{"rssi":NaN}', b'{"rssi":1e999}', b'{"rssi":-500}',
                    b'{"rssi":-50,"distance":-1}', b'\xff', b'[' * 2000]:
            self.assertFalse(self.state.ingest('espresense/devices/test/office', raw))
        self.assertEqual(len(self.state.devices), 0)
        self.assertEqual(self.state.invalid, 12)

    def test_oversize_and_topics(self):
        self.assertFalse(self.state.ingest('espresense/devices/x/office', b' ' * 4097))
        self.assertFalse(self.state.ingest('espresense/devices/x/office/report', b'{}'))
        self.assertFalse(self.state.ingest('espresense/devices/x/bad room', b'{"rssi":-50}'))
        self.assertFalse(self.state.ingest('espresense/settings/x/config', b'{"irk":"secret"}'))

    def test_retained_detection_rejected(self):
        self.assertFalse(self.state.ingest('espresense/devices/x/office', b'{"rssi":-50}', retained=True))
        self.assertFalse(self.state.devices)

    def test_retained_status_not_fresh_activity(self):
        self.assertTrue(self.state.ingest('espresense/rooms/office/status', b'online', retained=True, now=100))
        self.assertIsNone(self.state.nodes['office'].last_activity)
        self.assertTrue(self.state.active(self.state.nodes['office'], 101))
        self.assertFalse(self.state.active(self.state.nodes['office'], 221))

    def test_heartbeat_and_lwt(self):
        self.send()
        self.state.ingest('espresense/rooms/office/telemetry', b'{"uptime":123,"freeHeap":42000}', now=200)
        self.assertTrue(self.state.active(self.state.nodes['office'], 201))
        self.state.ingest('espresense/rooms/office/status', b'offline', now=202)
        self.assertFalse(self.state.active(self.state.nodes['office'], 202))
        self.assertIsNone(self.state.devices['test:phone'].room)

    def test_node_discovery(self):
        self.send(room='garage')
        self.assertIn('garage', self.state.nodes)
        self.assertEqual(self.state.devices['test:phone'].room, 'garage')

    def test_smoothing(self):
        self.cfg['presence']['alpha'] = 0.5
        self.send(rssi=-80)
        self.send(rssi=-40, now=101)
        self.assertEqual(self.state.devices['test:phone'].rooms['office'].rssi, -60)

    def test_hysteresis_and_dwell(self):
        self.send(rssi=-60)
        self.send('bedroom', -57, 101)
        self.assertEqual(self.state.devices['test:phone'].room, 'office')
        self.send('bedroom', -50, 102)
        self.state.tick(111)
        self.assertEqual(self.state.devices['test:phone'].room, 'office')
        self.send('bedroom', -50, 111)
        self.assertEqual(self.state.devices['test:phone'].room, 'bedroom')

    def test_challenger_loses_advantage_resets_dwell(self):
        self.send(rssi=-60)
        self.send('bedroom', -50, 101)
        self.send('bedroom', -70, 104)
        self.send('bedroom', -50, 106)
        self.send('bedroom', -50, 111)
        self.assertEqual(self.state.devices['test:phone'].room, 'office')

    def test_stale_and_retention(self):
        self.send()
        self.state.tick(131)
        self.assertIsNone(self.state.devices['test:phone'].room)
        self.state.tick(701)
        self.assertFalse(self.state.devices)

    def test_gap_resets_smoothing(self):
        self.cfg['presence']['alpha'] = .1
        self.send(rssi=-90)
        self.send(rssi=-40, now=131)
        self.assertEqual(self.state.devices['test:phone'].rooms['office'].rssi, -40)
        self.assertEqual(len(self.state.devices['test:phone'].rooms['office'].history), 1)

    def test_bounds(self):
        self.cfg['presence'].update(max_devices=3, max_nodes=4, history_length=4)
        for i in range(20):
            self.send(device=f'device:{i}')
        self.assertEqual(len(self.state.devices), 3)
        for i in range(20):
            self.send(room=f'room-{i}', device='device:19')
        self.assertEqual(len(self.state.nodes), 4)
        for i in range(20):
            self.send(device='device:19')
        self.assertEqual(len(self.state.devices['device:19'].rooms['office'].history), 4)
        for i in range(100):
            self.state.event('test event')
        self.assertEqual(len(self.state.events), 80)

    def test_allowlist_and_alias(self):
        self.cfg['allowlist'] = ['test:*']
        self.cfg['aliases'] = {'test:phone': 'My phone'}
        self.send(device='unknown')
        self.send()
        self.assertEqual(list(self.state.devices), ['test:phone'])
        self.assertEqual(self.state.devices['test:phone'].name, 'My phone')

    def test_private_identifier(self):
        secret = 'abcdef0123456789' * 2
        self.send(device='irk:' + secret, name='irk:' + secret)
        identifier = next(iter(self.state.devices))
        self.assertTrue(identifier.startswith('private:'))
        self.assertNotIn(secret, repr(self.state.devices))
        self.assertNotIn(secret, repr(self.state.events))
        self.cfg['allowlist'] = [identifier]
        self.send(device='irk:' + secret)
        self.assertEqual(len(self.state.devices), 1)

    def test_terminal_and_credential_redaction(self):
        d.REDACT.append('example-secret-credential')
        self.assertNotIn('example-secret-credential', d.safe_text('example-secret-credential'))
        self.assertNotIn('\x1b', d.safe_text('\x1b[31mtest\n'))
        self.assertNotIn('hunter', d.safe_text('password=hunter'))
        self.assertNotIn('user:pass', d.safe_text('mqtt://user:pass@host'))
        d.REDACT.clear()

    def test_invalid_mqtt_topic_encoding(self):
        class InvalidMessage:
            @property
            def topic(self):
                return b'\xff'.decode('utf-8')
        network = d.MQTT(self.state, {'username': 'test', 'password': 'test'})
        network.on_message(None, None, InvalidMessage())
        self.assertEqual(self.state.invalid, 1)

    def test_render_sizes_all_views(self):
        self.send(now=d.time.monotonic(), name='[red]literal[/red]')
        for width, height in [(40, 10), (60, 16), (80, 24), (120, 32), (160, 48)]:
            for mode in ['devices', 'rooms', 'events', 'nodes', 'house', 'floor']:
                console = Console(file=io.StringIO(), width=width, height=height, force_terminal=False)
                view = d.View()
                view.mode = mode
                frame = view.render(self.state, width, height)
                lines = console.render_lines(frame, console.options.update(height=height), pad=False)
                self.assertLessEqual(len(lines), height)
                self.assertTrue(all(sum(s.cell_length for s in line) <= width for line in lines))

    def house_text(self, view=None, now=100, width=128, height=48):
        view = view or d.View()
        view.mode = 'house'
        output = io.StringIO()
        Console(file=output, width=width, height=height).print(view.render(self.state, width, height, now))
        return output.getvalue()

    def test_house_live_and_toggle_restores_view(self):
        self.state.demo = False
        self.state.connection = 'CONNECTED'
        self.send(name='Actual phone')
        before = repr((self.state.devices, self.state.nodes, self.state.events, self.state.messages))
        view = d.View()
        view.mode, view.page, view.filter = 'rooms', 2, 'Actual'
        view.key('h')
        text = self.house_text(view)
        for label in ('ROOM PRESENCE MAP', 'Actual phone', 'OFFICE', 'BEDROOM', 'KITCHEN', 'COZY', 'GARAGE', 'Room: office'):
            self.assertIn(label, text)
        for label in ('DEMO', 'Sample signals', 'Alex phone', 'Sam watch'):
            self.assertNotIn(label, text)
        self.assertEqual(before, repr((self.state.devices, self.state.nodes, self.state.events, self.state.messages)))
        view.key('/')
        self.assertTrue(view.editing)
        view.key('\n')
        view.key('h')
        self.assertEqual((view.mode, view.page, view.filter), ('rooms', 2, 'Actual'))
        view.key('h')
        view.key('1')
        self.assertEqual(view.mode, 'devices')

    def test_house_room_changes_only_from_measurements(self):
        self.send(rssi=-60, name='Phone')
        view = d.View('test:phone')
        self.assertIn('Room: office', self.house_text(view))
        self.send('kitchen', -45, 101)
        self.assertIn('Room: office', self.house_text(view, 105))
        self.send('kitchen', -45, 110)
        self.assertIn('Room: kitchen', self.house_text(view, 110))
        self.assertIn('Room: away / unknown', self.house_text(view, 141))
        self.assertEqual(view.house.selected, 'test:phone')
        self.state.connected = False
        self.assertIn('Room: away / unknown', self.house_text(view, 111))

    def test_house_selection_filter_and_expired_device(self):
        self.send(device='test:a', name='Alpha')
        self.send(device='test:b', name='Beta')
        view = d.View()
        self.house_text(view)
        self.assertEqual(view.house.selected, 'test:a')
        view.key('n')
        self.house_text(view)
        self.assertEqual(view.house.selected, 'test:b')
        view.key('p')
        self.house_text(view)
        self.assertEqual(view.house.selected, 'test:a')
        self.state.devices.pop('test:a')
        self.assertIn('Waiting for device', self.house_text(view))
        self.assertEqual(view.house.selected, 'test:a')
        for key in '/Beta\n':
            view.key(key)
        self.house_text(view)
        self.assertEqual(view.house.selected, 'test:b')
        self.assertEqual(view.filter, 'Beta')

    def test_house_empty_offline_and_extra_node(self):
        self.state.demo = False
        text = self.house_text()
        self.assertIn('waiting for detections', text)
        self.assertNotIn('Alex', text)
        self.send(room='garage', name='Garage tag')
        text = self.house_text(now=101)
        self.assertIn('GARAGE', text)
        self.assertIn('BEDROOM', text)
        self.assertIn('Away / other: 0', text)
        self.assertIn('Garage tag', text)
        self.assertIn('Room: garage', text)
        self.state.ingest('espresense/rooms/garage/status', b'offline', now=102)
        self.assertIn('Room: away / unknown', self.house_text(now=102))
        self.assertIn('Away / other: 1', self.house_text(now=102))

    def test_house_wide_names_stay_in_bounds(self):
        for i in range(18):
            self.send(device=f'test:{i}', name='電話' * 20)
        text = d.HouseMap().plan(self.state, list(self.state.devices.values()), self.state.devices['test:0'], 76, 38, 100)
        from rich.cells import cell_len
        self.assertTrue(all(cell_len(line) == 76 for line in text.plain.splitlines()))
        self.assertIn('電話', text.plain)

    def test_floor_default_toggle_and_clean_display(self):
        self.state.demo = False
        self.state.connection = 'CONNECTED'
        self.send(name='My private phone')
        view = d.View('test:phone')
        self.assertEqual(view.mode, 'floor')
        output = io.StringIO()
        console = Console(file=output, width=128, height=48)
        frame = view.render(self.state, 128, 48, 100)
        console.print(frame)
        text = output.getvalue()
        for room in ('OFFICE', 'BEDROOM', 'KITCHEN', 'COZY', 'GARAGE'):
            self.assertIn(room, text)
        for label in ('My private phone', 'test:phone', 'RX', 'ONLINE', 'MQTT', 'Signal', 'dBm'):
            self.assertNotIn(label, text)
        self.assertEqual(frame.get_style_at_offset(console, frame.plain.index('OFFICE')).bgcolor.name, 'green')
        expired = view.render(self.state, 128, 48, 131)
        self.assertEqual(expired.get_style_at_offset(console, expired.plain.index('OFFICE')).bgcolor.name, 'bright_black')
        view.key('f')
        self.assertEqual(view.mode, 'house')
        view.key('2')
        view.page = 3
        view.key('f')
        self.assertEqual(view.mode, 'floor')
        view.key('f')
        self.assertEqual((view.mode, view.page), ('rooms', 3))
        view.key('f')
        view.key('/')
        self.assertEqual(view.mode, 'house')
        self.assertTrue(view.editing)

    def test_house_cycle_and_escape(self):
        view = d.View()
        view.mode = 'nodes'
        view.key('v')
        self.assertEqual(view.mode, 'house')
        view.key('\x1b')
        self.assertEqual(view.mode, 'nodes')
        view.key('v')
        view.key('v')
        self.assertEqual(view.mode, 'devices')

    def test_controls(self):
        view = d.View()
        view.mode = 'devices'
        for key in '/phone\nsavnp]':
            self.assertTrue(view.key(key))
        self.assertEqual(view.filter, 'phone')
        self.assertEqual(view.mode, 'rooms')
        self.assertTrue(view.active_only)
        view.key('c')
        self.assertEqual(view.filter, '')
        self.assertFalse(view.key('q'))

    def test_demo(self):
        d.demo_step(self.state, 1)
        self.assertEqual(len(self.state.devices), 4)
        self.assertEqual(len(self.state.nodes), len(self.cfg['rooms']))

    def test_invalid_config(self):
        for override in [{'presence': {'alpha': 2}}, {'mqtt': {'host': 'user:pass@host'}},
                         {'rooms': ['invalid/room']}, {'allowlist': 'oops'},
                         {'presence': {'max_devices': 3.5}}, {'refresh_seconds': 0}, {'tracked_device': 123}]:
            with tempfile.NamedTemporaryFile(mode='w', suffix='.json') as stream:
                json.dump(override, stream)
                stream.flush()
                with self.assertRaises(ValueError):
                    d.config_load(stream.name)


if __name__ == '__main__':
    unittest.main()
