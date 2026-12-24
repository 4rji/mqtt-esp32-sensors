#!/usr/bin/env python3
"""Exercise the Swift subscriber against a local protocol fixture, without packages.

Checks TCP fragmentation, QoS 1 acknowledgements, malformed JSON recovery,
node discovery, rejected authentication/subscriptions, reconnect and resubscribe.
All accounts are synthetic; real broker configuration is never touched.
"""
import json
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time


def packet(header, body):
    size = len(body)
    result = bytearray([header])
    while True:
        value = size % 128
        size //= 128
        result.append(value | (128 if size else 0))
        if not size:
            return bytes(result) + body


def string(value):
    raw = value.encode()
    return len(raw).to_bytes(2, 'big') + raw


def receive(connection):
    def read(size):
        data = b''
        while len(data) < size:
            chunk = connection.recv(size - len(data))
            if not chunk:
                raise AssertionError('Unexpected connection close')
            data += chunk
        return data
    header = read(1)[0]
    size = 0
    multiplier = 1
    for _ in range(4):
        value = read(1)[0]
        size += (value & 127) * multiplier
        if not value & 128:
            assert size < 8192
            return header, read(size)
        multiplier *= 128
    raise AssertionError('Malformed outbound packet')


def exercise(binary, mode):
    errors = []
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen(2)
    listener.settimeout(15)
    port = listener.getsockname()[1]

    def server():
        try:
            for attempt in range(2 if mode == 'reconnect' else 1):
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(8)
                    header, body = receive(connection)
                    assert header == 0x10 and body[:10] == bytes([0,4,77,81,84,84,4,0xC2,0,30])
                    assert body.endswith(string('fixture-user') + string('fixture-password'))
                    if mode == 'authentication':
                        connection.sendall(bytes([0x20,2,0,5]))
                        return
                    # Intentionally split a broker frame across TCP reads.
                    connection.sendall(bytes([0x20]))
                    time.sleep(.02)
                    connection.sendall(bytes([2,0,0]))
                    header, body = receive(connection)
                    expected = bytes([0,1]) + string('espresense/devices/+/+') + bytes([0])
                    expected += string('espresense/rooms/+/status') + bytes([1])
                    expected += string('espresense/rooms/+/telemetry') + bytes([0])
                    assert header == 0x82 and body == expected
                    if mode == 'subscription':
                        connection.sendall(bytes([0x90,5,0,1,0x80,0x80,0x80]))
                        return
                    connection.sendall(bytes([0x90,5,0,1,0,1,0]))
                    room = 'hallway'
                    topic = string('espresense/devices/phone:fixture/' + room)
                    connection.sendall(packet(0x31, topic + b'{"rssi":-20}'))
                    connection.sendall(packet(0x30, topic + b'not-json'))
                    connection.sendall(packet(0x32, topic + bytes([0,7]) + b'{"rssi":-54.2,"distance":1.1,"name":"Fixture phone"}'))
                    header, body = receive(connection)
                    assert header == 0x40 and body == bytes([0,7]), 'Missing QoS 1 acknowledgement'
                    if attempt == 0:
                        # Oversized inbound frame must be rejected and retried.
                        connection.sendall(bytes([0x30,0xFF,0x7F]))
                    else:
                        time.sleep(.3)
        except BaseException as error:
            errors.append(error)
        finally:
            listener.close()

    worker = threading.Thread(target=server, daemon=True)
    worker.start()
    arguments = [str(binary), '127.0.0.1', str(port)]
    if mode == 'reconnect':
        arguments.append('--reconnect')
    result = subprocess.run(arguments, input=json.dumps({'username': 'fixture-user', 'password': 'fixture-password'}),
                            text=True, capture_output=True, timeout=40)
    worker.join(timeout=5)
    assert not worker.is_alive(), 'Fixture did not stop'
    if errors:
        raise errors[0]
    if mode == 'reconnect':
        assert result.returncode == 0, result.stdout + result.stderr
        assert 'connection 2' in result.stdout and '5 receivers' in result.stdout
        assert '2 malformed' in result.stdout
    else:
        assert result.returncode == 1, 'Rejected authentication/subscription was accepted'
        assert 'MQTT authenticated' not in result.stdout
    assert 'fixture-password' not in result.stdout + result.stderr
    print('PASS:', mode)


def main():
    project = Path(__file__).resolve().parents[1]
    subprocess.run(['swift', 'build', '--package-path', str(project), '--product', 'PresenceProbe'], check=True)
    directory = subprocess.check_output(['swift', 'build', '--package-path', str(project), '--show-bin-path'], text=True).strip()
    binary = Path(directory) / 'PresenceProbe'
    for mode in ('reconnect', 'authentication', 'subscription'):
        exercise(binary, mode)
    print('Swift MQTT transport integration: all checks passed.')


if __name__ == '__main__':
    main()
