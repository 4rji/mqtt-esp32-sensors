#!/usr/bin/env python3
"""Provision dedicated native services; never edit package Mosquitto settings."""
import argparse
import getpass
import datetime
import ipaddress
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile


def validate_credentials(credentials):
    """Reject values that could inject password-file records or ACL directives."""
    if not isinstance(credentials, dict) or set(credentials) != {'dashboard', 'nodes'}:
        raise ValueError('Invalid credentials structure')
    if not isinstance(credentials['nodes'], dict):
        raise ValueError('Invalid node accounts')
    accounts = [('dashboard', credentials['dashboard'])]
    for room, account in credentials['nodes'].items():
        if not re.fullmatch(r'[a-z0-9][a-z0-9_-]{0,47}', room):
            raise ValueError('Invalid room name')
        accounts.append(('node_' + room, account))
    for expected, account in accounts:
        if not isinstance(account, dict) or set(account) != {'username', 'password'}:
            raise ValueError('Invalid account structure')
        password = account['password']
        if account['username'] != expected or not isinstance(password, str):
            raise ValueError('Invalid account')
        if not 1 <= len(password) <= 256 or any(not c.isprintable() for c in password):
            raise ValueError('Password must contain 1 to 256 printable characters')


def build_acl(credentials):
    validate_credentials(credentials)
    acl = ['# Managed by ESPresense-Dashboard', 'user dashboard',
           'topic read espresense/devices/+/+', 'topic read espresense/rooms/+/status',
           'topic read espresense/rooms/+/telemetry', '']
    for room, account in credentials['nodes'].items():
        acl += ['user ' + account['username'],
                'topic readwrite espresense/settings/+/config',
                f'topic write espresense/devices/+/{room}',
                f'topic write espresense/rooms/{room}/+',
                f'topic deny espresense/rooms/{room}/known_irks',
                f'topic read espresense/rooms/{room}/+/set', '']
    return '\n'.join(acl)


def install(project, owner, address, port, terminal, add_node, python,
            credentials_file=None, tracked_device=None, root=Path('/'),
            runner=subprocess.run, password_prompt=getpass.getpass):
    """Install on root; injectable paths/commands support isolated deployment tests."""
    project = Path(project).resolve()
    root = Path(root)
    user = pwd.getpwnam(owner)
    if user.pw_uid == 0 or not re.fullmatch(r'[a-z_][a-z0-9_-]*\$?', owner):
        raise SystemExit('Specify a non-root local user.')
    if int(terminal) not in range(2, 7):
        raise SystemExit('Select an unused virtual terminal from 2 to 6.')
    if not re.fullmatch(r"[A-Za-z0-9_./-]+", str(project)):
        raise SystemExit('Use a project path without whitespace or shell characters.')
    ip = ipaddress.ip_address(address)
    if ip.version != 4 or not ip.is_private or ip.is_unspecified or ip.is_loopback or ip.is_multicast:
        raise SystemExit('Bind to a concrete private LAN IPv4 address.')
    port = int(port)
    if not 1024 <= port <= 65535:
        raise SystemExit('Choose an unprivileged broker port.')
    if add_node and not re.fullmatch(r'[a-z0-9][a-z0-9_-]{0,47}', add_node):
        raise SystemExit('Invalid additional room name.')
    managed = root / 'etc/espresense-dashboard'
    marker = managed / '.managed'
    if managed.exists() and not marker.exists():
        raise SystemExit('Existing unowned configuration directory; refusing to overwrite.')
    units_dir = root / 'etc/systemd/system'
    for name in ('espresense-mqtt.service', 'espresense-dashboard.service'):
        dest = units_dir / name
        if dest.exists() and not dest.read_text().startswith('# Managed by ESPresense-Dashboard'):
            raise SystemExit('Unowned systemd unit exists; refusing to replace it.')
    config_path = project / 'config.json'
    config = json.loads((config_path if config_path.exists() else project / 'config.example.json').read_text())
    if config_path.exists():
        if config['mqtt']['host'] != address or config['mqtt']['port'] != port:
            raise SystemExit('Existing config endpoint differs. Use its --bind/--port or edit it explicitly.')
    else:
        config['mqtt'].update(host=address, port=port, credentials_file=str(managed / 'dashboard-auth.json'))
    if add_node and add_node not in config['rooms']:
        config['rooms'].append(add_node)
    if tracked_device is not None:
        if len(tracked_device) > 192 or not all(c.isprintable() for c in tracked_device):
            raise SystemExit('Invalid tracked device identifier.')
        config['tracked_device'] = tracked_device
    for room in config['rooms']:
        if not isinstance(room, str) or not re.fullmatch(r'[a-z0-9][a-z0-9_-]{0,47}', room):
            raise SystemExit('Invalid configured room name.')
    # Complete preflight and collect new passwords before modifying the system.
    if not (managed / 'mosquitto.conf').exists():
        with socket.socket() as sock:
            try:
                sock.bind((address, port))
            except OSError:
                raise SystemExit('MQTT port is occupied or address unavailable. Select --port/--bind.')
    secrets_path = project / 'private/mqtt-credentials.json'
    if secrets_path.exists():
        credentials = json.loads(secrets_path.read_text())
    elif credentials_file:
        source = Path(credentials_file)
        if not source.is_absolute() or source.stat().st_mode & 0o077:
            raise SystemExit('The credential import must use an absolute path and mode 0600.')
        credentials = json.loads(source.read_text())
    else:
        credentials = {'dashboard': {'username': 'dashboard', 'password': secrets.token_urlsafe(12)}, 'nodes': {}}
    validate_credentials(credentials)
    for room in config['rooms']:
        if room not in credentials['nodes']:
            if not sys.stdin.isatty() and password_prompt is getpass.getpass:
                raise SystemExit('New accounts require an interactive terminal or --credentials-file.')
            first = password_prompt(f'MQTT password for node_{room}: ')
            if first != password_prompt(f'Confirm password for node_{room}: '):
                raise SystemExit('Passwords do not match; no configuration was written.')
            credentials['nodes'][room] = {'username': 'node_' + room, 'password': first}
    validate_credentials(credentials)
    managed.mkdir(mode=0o750, exist_ok=True)
    mosq = pwd.getpwnam('mosquitto')
    os.chown(managed, 0, mosq.pw_gid)
    os.chmod(managed, 0o755)  # Auth file itself is root:owner 0640; no secrets in names.
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
    changed = set()

    def write(path, text, mode=0o644, uid=0, gid=0):
        path = Path(path)
        data = text.encode()
        if path.exists() and path.read_bytes() == data:
            os.chown(path, uid, gid)
            os.chmod(path, mode)
            return
        if path.exists():
            backup = path.with_name(path.name + '.bak.' + stamp)
            shutil.copy2(path, backup)
            os.chown(backup, path.stat().st_uid, path.stat().st_gid)
            os.chmod(backup, path.stat().st_mode & 0o777)
        fd, temp = tempfile.mkstemp(dir=path.parent, prefix='.new-')
        try:
            with os.fdopen(fd, 'wb') as stream:
                stream.write(data)
            os.chown(temp, uid, gid)
            os.chmod(temp, mode)
            os.replace(temp, path)
            changed.add(str(path))
        finally:
            if os.path.exists(temp):
                os.unlink(temp)

    write(marker, 'ESPresense-Dashboard managed configuration\n')
    private = project / 'private'
    private.mkdir(mode=0o700, exist_ok=True)
    os.chown(private, user.pw_uid, user.pw_gid)
    os.chmod(private, 0o700)
    write(secrets_path, json.dumps(credentials, indent=2) + '\n', 0o600, user.pw_uid, user.pw_gid)
    write(managed / 'dashboard-auth.json', json.dumps(credentials['dashboard']) + '\n', 0o640, 0, user.pw_gid)
    # Never put passwords on command lines or stdout. mosquitto_passwd hashes a
    # temporary, root-only password file through its supported conversion mode.
    passwd = managed / 'passwd'
    # Preserve existing hashes, including passwords changed by an administrator.
    previous = passwd.read_text() if passwd.exists() else ''
    existing_users = {line.split(':', 1)[0] for line in previous.splitlines()}
    missing = [a for a in [credentials['dashboard'], *credentials['nodes'].values()]
               if a['username'] not in existing_users]
    if missing:
        fd, temp = tempfile.mkstemp(dir=managed, prefix='.passwd-')
        try:
            with os.fdopen(fd, 'w') as stream:
                for account in missing:
                    stream.write(account['username'] + ':' + account['password'] + '\n')
            runner(['/usr/bin/mosquitto_passwd', '-U', temp], check=True, capture_output=True)
            write(passwd, previous + Path(temp).read_text(), 0o640, 0, mosq.pw_gid)
        finally:
            Path(temp).unlink(missing_ok=True)
    write(managed / 'acl', build_acl(credentials), 0o640, 0, mosq.pw_gid)
    broker = f'''# Managed by ESPresense-Dashboard; package defaults remain untouched.
    listener {port} {address}
    allow_anonymous false
    password_file {managed}/passwd
    acl_file {managed}/acl
    persistence true
    persistence_location {root / 'var/lib/espresense-mqtt'}/
    autosave_interval 60
    max_connections 32
    max_inflight_messages 10
    max_queued_messages 100
    max_packet_size 8192
    log_dest stderr
    log_type error
    connection_messages false
    '''
    broker = '\n'.join(line.strip() for line in broker.strip().splitlines()) + '\n'
    write(managed / 'mosquitto.conf', broker, 0o640, 0, mosq.pw_gid)
    write(config_path, json.dumps(config, indent=2) + '\n', 0o644, user.pw_uid, user.pw_gid)
    units = {
    'espresense-mqtt.service': f'''# Managed by ESPresense-Dashboard
    [Unit]
    Description=ESPresense dedicated native Mosquitto broker
    Wants=network-online.target
    After=network-online.target
    StartLimitIntervalSec=0
    [Service]
    Type=simple
    User=mosquitto
    Group=mosquitto
    StateDirectory=espresense-mqtt
    StateDirectoryMode=0700
    UMask=0077
    ExecStart=/usr/sbin/mosquitto -c {managed}/mosquitto.conf
    ExecReload=/bin/kill -HUP $MAINPID
    Restart=on-failure
    RestartSec=5
    NoNewPrivileges=yes
    ProtectSystem=strict
    ProtectHome=yes
    PrivateTmp=yes
    MemoryMax=64M
    TasksMax=16
    RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
    [Install]
    WantedBy=multi-user.target
    ''',
    'espresense-dashboard.service': f'''# Managed by ESPresense-Dashboard
    [Unit]
    Description=ESPresense terminal dashboard on HDMI tty{terminal}
    Wants=espresense-mqtt.service
    After=espresense-mqtt.service systemd-user-sessions.service getty@tty{terminal}.service
    Conflicts=getty@tty{terminal}.service
    StartLimitIntervalSec=0
    [Service]
    Type=simple
    User={owner}
    WorkingDirectory={project}
    Environment=TERM=linux
    Environment=LANG=C.UTF-8
    Environment=PYTHONDONTWRITEBYTECODE=1
    ExecStart={python} {project}/dashboard.py --config {config_path}
    ExecStartPre=+/usr/bin/chvt {terminal}
    Restart=on-failure
    RestartSec=5
    TimeoutStopSec=10
    StandardInput=tty
    StandardOutput=tty
    StandardError=journal
    TTYPath=/dev/tty{terminal}
    TTYReset=yes
    TTYVHangup=yes
    TTYVTDisallocate=yes
    NoNewPrivileges=yes
    ProtectSystem=strict
    ProtectHome=read-only
    PrivateTmp=yes
    MemoryMax=128M
    TasksMax=16
    Nice=5
    UMask=0077
    [Install]
    WantedBy=multi-user.target
    '''}
    for name, content in units.items():
        dest = units_dir / name
        write(dest, '\n'.join(line.strip() for line in content.strip().splitlines()) + '\n')
    runner(['systemd-analyze', 'verify', *(str(units_dir / x) for x in units)], check=True)
    # Reserve the dashboard VT so logind cannot launch a competing login prompt.
    runner(['systemctl', 'mask', '--now', f'getty@tty{terminal}.service'], check=True)
    runner(['systemctl', 'daemon-reload'], check=True)
    runner(['systemctl', 'enable', *units], check=True)
    for unit in units:
        active = runner(['systemctl', 'is-active', '--quiet', unit]).returncode == 0
        config_changed = any(p.startswith(str(managed)) for p in changed) if unit == 'espresense-mqtt.service' else str(config_path) in changed
        if not active or config_changed or str(units_dir / unit) in changed:
            runner(['systemctl', 'restart', unit], check=True)
    versions = subprocess.check_output(['dpkg-query', '-W', 'mosquitto', 'python3', 'python3-rich', 'python3-paho-mqtt'], text=True)
    write(private / 'installed-versions.txt', versions, 0o600, user.pw_uid, user.pw_gid)
    print('Installed project: ' + str(project))
    print('Private credential file: ' + str(secrets_path))
    print(f'MQTT endpoint: {address}:{port}; dashboard: /dev/tty{terminal}; administrative console unchanged.')
    return changed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, required=True)
    parser.add_argument('--user', required=True)
    parser.add_argument('--bind', required=True)
    parser.add_argument('--port', type=int, default=1883)
    parser.add_argument('--tty', type=int, default=2)
    parser.add_argument('--add-node', default='')
    parser.add_argument('--python', required=True)
    parser.add_argument('--credentials-file', type=Path)
    parser.add_argument('--track')
    args = parser.parse_args()
    if os.geteuid() != 0:
        parser.error('Run the project installer with sudo.')
    try:
        install(args.project, args.user, args.bind, args.port, args.tty,
                args.add_node, args.python, args.credentials_file, args.track)
    except (ValueError, KeyError, OSError, subprocess.SubprocessError):
        raise SystemExit('Installation failed. Check configuration, file permissions and service status; secret values are not printed.') from None


if __name__ == '__main__':
    main()
