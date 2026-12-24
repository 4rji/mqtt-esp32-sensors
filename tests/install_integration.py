#!/usr/bin/env python3
"""Test provisioning in temporary directories without changing real services.

Requires root and installed Debian dependencies. Service calls are recorded;
systemd unit verification, password hashing and MQTT authentication are real.
This does not test APT bootstrapping, a reboot or physical console activation.
"""
import argparse
import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.provision import install
from mqtt_integration import checks, wait_for


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--user', required=True, help='Existing non-root application owner')
    parser.add_argument('--bind', required=True, help='An assigned private LAN IPv4 address')
    args = parser.parse_args()
    if os.geteuid() != 0:
        parser.error('Run as root; all generated files stay in a temporary directory.')
    source = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix='espdash-install-test-') as temp:
        root = Path(temp)
        project = root / 'project'
        project.mkdir()
        (root / 'etc/systemd/system').mkdir(parents=True)
        for name in ('config.example.json', 'dashboard.py'):
            shutil.copyfile(source / name, project / name)
        calls = []

        def runner(command, **kwargs):
            if command[0] == 'systemctl':
                calls.append(command)
                return subprocess.CompletedProcess(command, 0)
            return subprocess.run(command, **kwargs)

        with socket.socket() as sock:
            sock.bind((args.bind, 0))
            port = sock.getsockname()[1]

        def provision(add_node='', tracked=None):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                changed = install(project, args.user, args.bind, port, 2, add_node,
                                  sys.executable, tracked_device=tracked, root=root,
                                  runner=runner, password_prompt=lambda _: 'test-node')
            assert 'test-node' not in output.getvalue(), 'Password printed'
            return changed

        assert provision(), 'Initial installation did not write configuration'
        managed = root / 'etc/espresense-dashboard'
        passwd = managed / 'passwd'
        initial_hashes = passwd.read_bytes()
        credentials_path = project / 'private/mqtt-credentials.json'
        credentials = json.loads(credentials_path.read_text())
        assert credentials_path.stat().st_mode & 0o777 == 0o600
        assert (managed / 'dashboard-auth.json').stat().st_mode & 0o777 == 0o640
        assert 'node_garage' in initial_hashes.decode()
        calls.clear()
        assert not provision(), 'Second installation rewrote unchanged configuration'
        assert passwd.read_bytes() == initial_hashes, 'Password hashes changed on rerun'
        assert not any('restart' in call for call in calls), 'Unchanged services restarted'
        provision('hallway', 'phone:test')
        assert passwd.read_bytes().startswith(initial_hashes), 'Adding a node reset existing passwords'
        config = json.loads((project / 'config.json').read_text())
        assert config['tracked_device'] == 'phone:test' and 'hallway' in config['rooms']
        assert list(project.glob('config.json.bak.*')), 'Changed config was not backed up'
        assert list(managed.glob('passwd.bak.*')), 'Changed password file was not backed up'
        assert not (root / 'etc/mosquitto').exists(), 'Package configuration was touched'
        assert all('tty1' not in ' '.join(call) for call in calls), 'Administrative console touched'
        assert ['systemctl', 'mask', '--now', 'getty@tty2.service'] in calls
        dashboard_unit = (root / 'etc/systemd/system/espresense-dashboard.service').read_text()
        assert 'ExecStartPre=+/usr/bin/chvt 2' in dashboard_unit
        assert '--demo' not in dashboard_unit
        # An endpoint mismatch must fail before changing credentials or config.
        before = {p: p.read_bytes() for p in managed.iterdir() if p.is_file()}
        try:
            install(project, args.user, args.bind, port + 1 if port < 65535 else port - 1,
                    2, '', sys.executable, root=root, runner=runner)
        except SystemExit:
            pass
        else:
            raise AssertionError('Conflicting endpoint was accepted')
        assert all(path.read_bytes() == data for path, data in before.items())
        print('INSTALL: fresh configuration, repeated install, password preservation, new node, backups, permissions, console unit and preflight PASS')

        # Exercise the generated broker configuration itself, with temporary data.
        state_dir = root / 'var/lib/espresense-mqtt'
        state_dir.mkdir(parents=True)
        credentials = json.loads(credentials_path.read_text())
        test_config = root / 'broker-test.conf'
        test_config.write_text('user root\n' + (managed / 'mosquitto.conf').read_text())
        broker = subprocess.Popen(['/usr/sbin/mosquitto', '-c', str(test_config)],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            def ready():
                if broker.poll() is not None:
                    raise AssertionError('Generated broker configuration failed to start')
                try:
                    with socket.create_connection((args.bind, port), timeout=.2):
                        return True
                except OSError:
                    return False
            wait_for(ready)
            checks(args.bind, port, credentials)
        finally:
            broker.terminate()
            broker.wait(timeout=5)
    print('INSTALL: isolated generated broker authentication and ACLs PASS; real services unchanged')


if __name__ == '__main__':
    main()
