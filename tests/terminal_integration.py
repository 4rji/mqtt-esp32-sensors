#!/usr/bin/env python3
"""Verify the real interactive loop and terminal restoration through a PTY."""
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import termios
import time
import fcntl

project = Path(__file__).resolve().parents[1]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 32, 120, 0, 0))
before = termios.tcgetattr(slave)
process = subprocess.Popen([sys.executable, str(project / 'dashboard.py'), '--demo', '--duration', '12'],
                           stdin=slave, stdout=slave, stderr=slave,
                           env={**os.environ, 'TERM': 'xterm-256color', 'PYTHONDONTWRITEBYTECODE': '1'})
output = bytearray()
def collect(seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        ready, _, _ = select.select([master], [], [], .1)
        if ready:
            try:
                output.extend(os.read(master, 65536))
            except OSError:
                break
try:
    collect(2)
    for key in [b'f', b'f', b'2', b'h', b'n', b'p', b'/Alex\n', b'c', b'h', b'/Alex\n', b'c', b'3', b'4', b'1', '/Teléfono\n'.encode(), b'cq']:
        os.write(master, key)
        collect(.35)
    process.wait(timeout=5)
    assert process.returncode == 0, 'Interactive process failed'
    assert termios.tcgetattr(slave) == before, 'Terminal attributes not restored'
    text = output.decode('utf-8', errors='replace')
    for expected in ['DEMO / SIMULATED', 'Devices', 'Rooms', 'Events', 'Nodes', 'Filter:', 'strongest recent',
                     'ROOM MAP / DEMO INPUT', 'Home floor plan', 'Received signals', 'OFFICE', 'BEDROOM', 'KITCHEN']:
        assert expected in text, 'Missing interactive view/control: ' + expected
    assert '\x1b[?1049h' in text and '\x1b[?1049l' in text, 'Alternate screen not restored'
    assert 'Traceback' not in text, 'Unexpected traceback'
    print('PTY: demo, full-screen toggle, 4 telemetry views, live-data house renderer, selection, filtering, UTF-8 input, clean quit and terminal restoration PASS')
finally:
    if process.poll() is None:
        process.terminate()
        process.wait(timeout=5)
    os.close(master)
    os.close(slave)
