#!/usr/bin/env python3
"""Exercise an isolated broker with production ACLs and temporary test accounts.
Creates its own ACL and accounts; never uses the live broker unless requested.
Run as root so the isolated broker can access its private temporary directory.
"""
import argparse
from collections import deque
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import dashboard as d
from scripts.provision import build_acl
import paho.mqtt.client as mqtt


def wait_for(predicate, timeout=8):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if predicate():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for expected MQTT behavior')


class Peer:
    def __init__(self, host, port, account=None):
        self.messages = deque(maxlen=32)
        self.connected = threading.Event()
        self.published = {}
        self.subscribed = threading.Event()
        self.accepted = False
        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, protocol=mqtt.MQTTv5)
        if account:
            self.client.username_pw_set(account['username'], account['password'])
        self.client.on_connect = self.on_connect
        self.client.on_message = lambda c, u, m: self.messages.append((m.topic, m.payload))
        self.client.on_publish = lambda c, u, mid, reason, p: self.published.update({mid: not reason.is_failure})
        self.client.on_subscribe = lambda *args: self.subscribed.set()
        self.client.connect(host, port, keepalive=10)
        self.client.loop_start()
        assert self.connected.wait(5), 'Missing CONNACK'

    def on_connect(self, c, u, flags, reason, props):
        self.accepted = not reason.is_failure
        self.connected.set()

    def subscribe(self, topic):
        self.subscribed.clear()
        self.client.subscribe(topic, 1)
        assert self.subscribed.wait(5), 'Missing SUBACK'

    def publish(self, topic, payload, retain=False):
        info = self.client.publish(topic, payload, qos=1, retain=retain)
        wait_for(lambda: info.mid in self.published)
        return self.published.pop(info.mid)

    def close(self):
        self.client.disconnect()
        self.client.loop_stop()


def checks(host, port, credentials, isolated=True):
    peers = []
    def peer(account=None):
        result = Peer(host, port, account)
        peers.append(result)
        return result
    try:
        assert not peer().accepted, 'Anonymous access allowed'
        assert not peer({'username': 'dashboard', 'password': 'deliberately-invalid-test-password'}).accepted, 'Invalid password accepted'
        viewer = peer(credentials['dashboard'])
        assert viewer.accepted, 'Dashboard authentication failed'
        viewer.subscribe('espresense/#')
        for room in credentials['nodes']:
            node = peer(credentials['nodes'][room])
            assert node.accepted, 'Node authentication failed'
            topic = f'espresense/devices/integration:probe/{room}'
            assert node.publish(topic, '{"id":"integration:probe","rssi":-65,"distance":2.0}'), 'Permitted detection denied'
            wait_for(lambda: any(t == topic for t, p in viewer.messages))
            other = 'bedroom' if room != 'bedroom' else 'office'
            assert not node.publish(f'espresense/devices/integration:probe/{other}', '{"rssi":-20}'), 'Cross-room publication allowed'
            assert not node.publish(f'espresense/rooms/{other}/status', 'online'), 'Cross-room status allowed'
            assert not node.publish(f'espresense/rooms/{room}/known_irks', 'synthetic-redaction-check'), 'Sensitive settings publication allowed'
            assert not node.publish(f'espresense/rooms/{room}/restart/set', 'x'), 'Node command publication allowed'
        assert not viewer.publish('espresense/devices/integration:probe/office', '{"rssi":-20}'), 'Read-only dashboard can publish'
        # Nodes must not consume detections from other rooms.
        restricted = peer(credentials['nodes']['office'])
        restricted.subscribe('espresense/devices/+/+')
        publisher = peer(credentials['nodes']['bedroom'])
        publisher.publish('espresense/devices/integration:privacy/bedroom', '{"rssi":-70}')
        time.sleep(.3)
        assert not restricted.messages, 'Node can read detection stream'
        # A broad subscriber still receives only its authorized topics.
        publisher.publish('espresense/rooms/bedroom/known_macs', 'synthetic-private-setting')
        time.sleep(.3)
        assert not any(t.endswith('/known_macs') for t, p in viewer.messages), 'Dashboard can read settings'
        if isolated:
            enrollment = 'espresense/settings/integration:enrollment/config'
            restricted.messages.clear()
            restricted.subscribe('espresense/settings/+/config')
            assert publisher.publish(enrollment, '{"id":"integration:enrolled"}', retain=True), 'Enrollment exchange denied'
            wait_for(lambda: any(t == enrollment for t, _ in restricted.messages))
            time.sleep(.3)
            assert not any(t == enrollment for t, _ in viewer.messages), 'Dashboard can read enrollment'
            assert not viewer.publish(enrollment, '{}'), 'Dashboard can change enrollment'
        print(('ISOLATED' if isolated else 'LIVE') + f': authentication, all {len(credentials["nodes"])} node accounts, delivery and topic ACLs PASS')
    finally:
        for p in peers:
            p.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--live', action='store_true')
    parser.add_argument('--acl-file', type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    cfg = d.config_load(project / ('config.json' if args.live else 'config.example.json'))
    if args.live:
        credentials = json.loads((project / 'private/mqtt-credentials.json').read_text())
        checks(cfg['mqtt']['host'], cfg['mqtt']['port'], credentials, False)
    with tempfile.TemporaryDirectory(prefix='espdash-mqtt-test-') as tmp:
        root = Path(tmp)
        # Never duplicate or alter production passwords in the isolated test.
        credentials = {'dashboard': {'username': 'dashboard', 'password': 'test-viewer'},
                       'nodes': {room: {'username': 'node_' + room, 'password': 'test-' + room}
                                 for room in cfg['rooms']}}
        acl = args.acl_file or root / 'acl'
        if not args.acl_file:
            acl.write_text(build_acl(credentials))
        passwd = root / 'passwd'
        passwd.write_text(''.join(account['username'] + ':' + account['password'] + '\n'
                                 for account in [credentials['dashboard'], *credentials['nodes'].values()]))
        passwd.chmod(0o600)
        subprocess.run(['/usr/bin/mosquitto_passwd', '-U', str(passwd)], check=True, capture_output=True)
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            port = sock.getsockname()[1]
        config = root / 'mosquitto.conf'
        config.write_text(f'''user root
listener {port} 127.0.0.1
allow_anonymous false
password_file {passwd}
acl_file {acl}
persistence true
persistence_location {root}/
autosave_interval 1
log_dest stderr
log_type error
connection_messages false
''')
        broker = None
        network = None
        def start():
            process = subprocess.Popen(['/usr/sbin/mosquitto', '-c', str(config)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            def ready():
                if process.poll() is not None:
                    raise AssertionError('Isolated broker exited')
                try:
                    with socket.create_connection(('127.0.0.1', port), timeout=.2):
                        return True
                except OSError:
                    return False
            wait_for(ready)
            return process
        try:
            broker = start()
            checks('127.0.0.1', port, credentials)
            cfg['mqtt'].update(host='127.0.0.1', port=port)
            state = d.State(cfg)
            network = d.MQTT(state, credentials['dashboard'])
            network.start()
            wait_for(lambda: state.connected)
            node = Peer('127.0.0.1', port, credentials['nodes']['office'])
            try:
                node.publish('espresense/devices/integration:parse/office', '{"id":"integration:parse","rssi":-55.5,"distance":1.2,"name":"Test beacon","rssi@1m":-59}')
                wait_for(lambda: 'integration:parse' in state.devices)
                node.publish('espresense/devices/integration:parse/office', 'not-json')
                wait_for(lambda: state.invalid == 1)
            finally:
                node.close()
            assert state.devices['integration:parse'].room == 'office'
            print('ISOLATED: real subscriber JSON parsing and malformed-message recovery PASS')
            # Test discovery through the MQTT callback using one of the authorized rooms.
            with state.lock:
                state.nodes.pop('kitchen')
            node = Peer('127.0.0.1', port, credentials['nodes']['kitchen'])
            try:
                node.publish('espresense/rooms/kitchen/status', 'online')
                wait_for(lambda: 'kitchen' in state.nodes)
            finally:
                node.close()
            print('ISOLATED: automatic node discovery over MQTT PASS')
            broker.terminate()
            broker.wait(timeout=5)
            wait_for(lambda: not state.connected)
            broker = start()
            wait_for(lambda: state.connected and state.connects >= 2, timeout=40)
            node = Peer('127.0.0.1', port, credentials['nodes']['office'])
            try:
                node.subscribe('espresense/settings/integration:enrollment/config')
                wait_for(lambda: any(t == 'espresense/settings/integration:enrollment/config'
                                     and payload == b'{"id":"integration:enrolled"}'
                                     for t, payload in node.messages))
                node.publish('espresense/devices/integration:after-reconnect/office', '{"rssi":-51}')
                wait_for(lambda: 'integration:after-reconnect' in state.devices)
            finally:
                node.close()
            print('ISOLATED: retained enrollment persistence, broker restart, automatic reconnect and resubscription PASS')
        finally:
            if network:
                network.stop()
            if broker and broker.poll() is None:
                broker.terminate()
                broker.wait(timeout=5)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
