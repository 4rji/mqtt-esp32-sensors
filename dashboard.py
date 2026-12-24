#!/usr/bin/env python3
"""Standalone ESPresense terminal dashboard. No network access in demo mode.

Visual conventions and spark() adapted from 4rji/MQTT-power-location-Dashboard
(gps_dashboard.py and exemple_power.py), reviewed 2026-12-23.
"""
from __future__ import annotations

import argparse
import codecs
from collections import OrderedDict, deque
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime
import fnmatch
import hashlib
import json
import math
import os
from pathlib import Path
import random
import re
import select
import signal
import sys
import termios
import threading
import time
import tty
import unicodedata

import paho.mqtt.client as mqtt
from rich.console import Console, Group
from rich.cells import cell_len
from rich import box
from rich.layout import Layout
from rich.live import Live
from rich.panel import Panel
from rich.table import Table
from rich.text import Text

BASE = Path(__file__).resolve().parent
DEFAULTS = {
    "mqtt": {"host": "127.0.0.1", "port": 1883,
             "credentials_file": "/etc/espresense-dashboard/dashboard-auth.json"},
    "rooms": ["office", "bedroom", "kitchen", "garage"],
    "aliases": {}, "allowlist": [], "tracked_device": "",
    "presence": {"alpha": 0.35, "stale_seconds": 30, "node_timeout": 120,
                 "hysteresis_db": 6, "hold_seconds": 8, "retention_seconds": 600,
                 "max_devices": 256, "max_nodes": 32, "history_length": 32},
    "refresh_seconds": 1.0,
}
TOPICS = [("espresense/devices/+/+", 0), ("espresense/rooms/+/status", 1),
          ("espresense/rooms/+/telemetry", 0)]
REDACT = []


def safe_text(value, limit=80):
    """Only display bounded, printable text; never render wire text as markup."""
    text = str(value) if isinstance(value, (str, int, float)) else ""
    for secret in REDACT:
        if secret:
            text = text.replace(secret, "[redacted]")
    text = re.sub(r"(?i)irk:[^\s/]+", "irk:[redacted]", text)
    text = re.sub(r"(?i)(?:[0-9a-f]{2}[:-]){15}[0-9a-f]{2}|[0-9a-f]{32,}", "[redacted]", text)
    text = re.sub(r"(?i)(password|passwd|credential|token|secret|known_irks|enrollment.key)\s*[:=].*", "[redacted]", text)
    text = re.sub(r"(?i)(mqtts?://)[^\s/]*@", r"\1[redacted]@", text)
    return "".join(c if c.isprintable() else " " for c in text)[:limit]


def public_id(identifier):
    if re.search(r"(?i)irk:|[0-9a-f]{32,}", identifier):
        return "private:" + hashlib.sha256(identifier.encode()).hexdigest()[:12]
    return safe_text(identifier, 96)


def config_load(path=None):
    cfg = json.loads(json.dumps(DEFAULTS))
    if path is not None:
        data = json.loads(Path(path).read_text())
        if not isinstance(data, dict) or set(data) - set(cfg):
            raise ValueError("Invalid configuration")
        for key, value in data.items():
            if key in ("mqtt", "presence"):
                if not isinstance(value, dict) or set(value) - set(cfg[key]):
                    raise ValueError("Invalid configuration section")
                cfg[key].update(value)
            else:
                cfg[key] = value
    p = cfg["presence"]
    ranges = {"alpha": (0.01, 1), "stale_seconds": (2, 600),
              "node_timeout": (10, 3600), "hysteresis_db": (0, 40),
              "hold_seconds": (0, 120), "retention_seconds": (30, 86400),
              "max_devices": (1, 2048), "max_nodes": (3, 128), "history_length": (2, 128)}
    for key, (lo, hi) in ranges.items():
        if not number(p[key]) or not lo <= p[key] <= hi:
            raise ValueError("Invalid presence setting")
        if key in ("max_devices", "max_nodes", "history_length") and not isinstance(p[key], int):
            raise ValueError("Integer limit required")
    if p["retention_seconds"] < p["stale_seconds"]:
        raise ValueError("Retention must exceed measurement lifetime")
    if not number(cfg["refresh_seconds"]) or not 0.25 <= cfg["refresh_seconds"] <= 10:
        raise ValueError("Invalid refresh period")
    if not isinstance(cfg["rooms"], list) or len(cfg["rooms"]) > p["max_nodes"] or not all(room_valid(x) for x in cfg["rooms"]):
        raise ValueError("Invalid room names")
    if not isinstance(cfg["aliases"], dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in cfg["aliases"].items()):
        raise ValueError("Invalid aliases")
    if not isinstance(cfg["allowlist"], list) or not all(isinstance(x, str) and len(x) <= 256 for x in cfg["allowlist"]):
        raise ValueError("Invalid allowlist")
    if not isinstance(cfg["tracked_device"], str) or len(cfg["tracked_device"]) > 192:
        raise ValueError("Invalid tracked device")
    m = cfg["mqtt"]
    if not isinstance(m["port"], int) or isinstance(m["port"], bool) or not 1 <= m["port"] <= 65535:
        raise ValueError("Invalid broker port")
    if not isinstance(m["host"], str) or not re.fullmatch(r"[a-zA-Z0-9.:-]{1,253}", m["host"]):
        raise ValueError("Invalid broker host")
    if not isinstance(m["credentials_file"], str) or not Path(m["credentials_file"]).is_absolute():
        raise ValueError("Credentials path must be absolute")
    return cfg


def number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def room_valid(room):
    return isinstance(room, str) and re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,47}", room) is not None


@dataclass
class Measurement:
    rssi: float
    distance: float | None
    seen: float
    history: deque


@dataclass
class Device:
    identifier: str
    name: str
    seen: float
    rooms: dict = field(default_factory=dict)
    room: str | None = None
    candidate: str | None = None
    candidate_since: float = 0


@dataclass
class Node:
    room: str
    last_activity: float | None = None
    health_time: float | None = None
    status: str = "unknown"
    detections: int = 0


class State:
    def __init__(self, config, demo=False):
        self.cfg, self.p, self.demo = config, config["presence"], demo
        self.lock = threading.RLock()
        self.devices = OrderedDict()
        self.nodes = OrderedDict((r, Node(r)) for r in config["rooms"])
        self.events = deque(maxlen=80)
        self.started = time.monotonic()
        self.connected = demo
        self.connected_since = self.started if demo else None
        self.connection = "SIMULATED" if demo else "CONNECTING"
        self.messages = self.invalid = self.ignored = self.dropped = self.connects = 0

    def event(self, text):
        self.events.appendleft((datetime.now().strftime("%H:%M:%S"), safe_text(text, 180)))

    def node(self, room):
        if room not in self.nodes:
            if len(self.nodes) >= self.p["max_nodes"]:
                self.dropped += 1
                return None
            self.nodes[room] = Node(room)
            self.event(f"Node discovered: {room}")
        return self.nodes[room]

    def active(self, node, now):
        return (self.connected and node.status != "offline" and node.health_time is not None
                and now - node.health_time <= self.p["node_timeout"])

    def recent(self, device, now):
        return {r: m for r, m in device.rooms.items()
                if now - m.seen <= self.p["stale_seconds"] and self.active(self.nodes[r], now)}

    def estimate(self, device, now, new_sample=False):
        recent = self.recent(device, now)
        best = max(recent, key=lambda r: recent[r].rssi) if recent else None
        previous = device.room
        if device.room not in recent:
            device.room, device.candidate = best, None
        elif best == device.room:
            device.candidate = None
        elif recent[best].rssi - recent[device.room].rssi >= self.p["hysteresis_db"]:
            if device.candidate != best:
                device.candidate, device.candidate_since = best, now
            # Require a fresh observation after the dwell period, not just a timer.
            if new_sample and recent[best].seen - device.candidate_since >= self.p["hold_seconds"]:
                device.room, device.candidate = best, None
        else:
            device.candidate = None
        if previous != device.room:
            self.event(f"{device.name or device.identifier}: {previous or 'away'} -> {device.room or 'away'}")

    def ingest(self, topic, payload, retained=False, now=None):
        now = time.monotonic() if now is None else now
        with self.lock:
            try:
                if not isinstance(topic, str) or len(topic) > 512 or len(payload) > 4096:
                    raise ValueError()
                parts = topic.split("/")
                if len(parts) != 4 or parts[0] != "espresense":
                    self.ignored += 1
                    return False
                family, ident, tail = parts[1:]
                if family == "rooms":
                    if tail not in ("status", "telemetry"):
                        self.ignored += 1
                        return False
                    if not room_valid(ident):
                        raise ValueError()
                    if tail == "status":
                        status = payload.decode("utf-8").strip().strip('"').lower()
                        if status not in ("online", "offline"):
                            raise ValueError()
                    else:
                        if not isinstance(json.loads(payload), dict):
                            raise ValueError()
                        status = "online"
                    node = self.node(ident)
                    if node is None:
                        return False
                    if node.status != status:
                        self.event(f"Node {ident}: {status}" + (" (retained)" if retained else ""))
                    node.status, node.health_time = status, now
                    if not retained:
                        node.last_activity = now
                    self.messages += 1
                    if status == "offline":
                        for device in self.devices.values():
                            self.estimate(device, now)
                    return True
                if family != "devices":
                    self.ignored += 1
                    return False
                if not ident or len(ident) > 192 or not room_valid(tail) or any(c in ident for c in "+#\x00"):
                    raise ValueError()
                # Device detections are non-retained. Replayed detections are not presence.
                if retained:
                    self.ignored += 1
                    return False
                data = json.loads(payload)
                if not isinstance(data, dict) or not number(data.get("rssi")) or not -127 <= data["rssi"] <= 0:
                    raise ValueError()
                distance = data.get("distance")
                if distance is not None and (not number(distance) or not 0 <= distance <= 10000):
                    raise ValueError()
                identifier = public_id(ident)
                node = self.node(tail)
                if node is None:
                    return False
                node.status, node.health_time, node.last_activity = "online", now, now
                node.detections += 1
                self.messages += 1
                allowed = self.cfg["allowlist"]
                if allowed and not any(fnmatch.fnmatchcase(identifier, p) for p in allowed):
                    self.ignored += 1
                    return False
                name = safe_text(self.cfg["aliases"].get(identifier, data.get("name", "")), 48)
                if identifier not in self.devices:
                    if len(self.devices) >= self.p["max_devices"]:
                        self.devices.popitem(last=False)
                        self.dropped += 1
                    self.devices[identifier] = Device(identifier, name, now)
                    self.event(f"Detected {name or identifier} in {tail}")
                device = self.devices[identifier]
                self.devices.move_to_end(identifier)
                device.seen = now
                if name:
                    device.name = name
                old = device.rooms.get(tail)
                if old is None or now - old.seen > self.p["stale_seconds"]:
                    old = Measurement(data["rssi"], distance, now, deque(maxlen=self.p["history_length"]))
                    device.rooms[tail] = old
                else:
                    old.rssi += self.p["alpha"] * (data["rssi"] - old.rssi)
                    old.distance = distance
                    old.seen = now
                old.history.append(old.rssi)
                self.estimate(device, now, new_sample=True)
                return True
            except (ValueError, TypeError, UnicodeError, RecursionError, OverflowError):
                # Never retain a payload, topic, exception, or enrollment/config fields.
                self.invalid += 1
                return False

    def tick(self, now=None):
        now = time.monotonic() if now is None else now
        with self.lock:
            for key, device in list(self.devices.items()):
                self.estimate(device, now)
                if now - device.seen > self.p["retention_seconds"]:
                    del self.devices[key]


class MQTT:
    def __init__(self, state, auth):
        self.state = state
        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2,
                                  client_id=f"espdash-{os.getpid()}-{random.randrange(65536):04x}")
        self.client.username_pw_set(auth["username"], auth["password"])
        self.client.reconnect_delay_set(min_delay=1, max_delay=30)
        self.client.connect_timeout = 5
        self.client.on_connect = self.on_connect
        self.client.on_disconnect = self.on_disconnect
        self.client.on_connect_fail = self.on_fail
        self.client.on_subscribe = self.on_subscribe
        self.client.on_message = self.on_message

    def on_connect(self, client, userdata, flags, reason, properties):
        with self.state.lock:
            self.state.connected = False
            self.state.connection = "AUTH/CONNECT FAILED" if reason.is_failure else "SUBSCRIBING"
            if not reason.is_failure:
                client.subscribe(TOPICS)

    def on_subscribe(self, client, userdata, mid, reasons, properties):
        with self.state.lock:
            ok = len(reasons) == len(TOPICS) and all(not r.is_failure for r in reasons)
            self.state.connected = ok
            self.state.connected_since = time.monotonic() if ok else None
            self.state.connection = "CONNECTED" if ok else "SUBSCRIPTION DENIED"
            if ok:
                self.state.connects += 1
                self.state.event("MQTT connected; subscriptions active")

    def on_disconnect(self, client, userdata, flags, reason, properties):
        with self.state.lock:
            self.state.connected = False
            self.state.connected_since = None
            self.state.connection = "RECONNECTING"
            self.state.event("MQTT disconnected; retrying")

    def on_fail(self, client, userdata):
        with self.state.lock:
            self.state.connection = "RECONNECTING"
            self.state.connected = False

    def on_message(self, client, userdata, message):
        try:
            self.state.ingest(message.topic, message.payload, message.retain)
        except (UnicodeError, ValueError):
            # Paho decodes topic bytes lazily; invalid UTF-8 must not kill its loop.
            with self.state.lock:
                self.state.invalid += 1

    def start(self):
        cfg = self.state.cfg["mqtt"]
        self.client.connect_async(cfg["host"], cfg["port"], keepalive=30)
        self.client.loop_start()

    def stop(self):
        self.client.disconnect()
        self.client.loop_stop()


def node_label(state, node, now):
    """Keep receiver connectivity separate from the device's signal strength."""
    if not state.connected:
        return "UNKNOWN", "yellow"
    if state.active(node, now):
        return "ONLINE", "bold green"
    if node.status == "offline" or node.health_time is not None:
        return "OFFLINE", "bold red"
    return "NO DATA", "yellow"


def spark(values, lo=-100, hi=-35, width=16):
    """Fixed-width sparkline adapted from the reference dashboard."""
    chars = "▁▂▃▄▅▆▇█"
    return "".join(chars[int(min(1, max(0, (v - lo) / (hi - lo))) * 7)]
                   for v in list(values)[-width:]).ljust(width)


def bars(value, width=8):
    filled = int(width * min(1, max(0, (value + 100) / 65)))
    color = "green" if value >= -65 else "yellow"
    return Text("█" * filled + "░" * (width - filled), style=color)


def age(when, now):
    if when is None:
        return "--"
    seconds = max(0, int(now - when))
    return f"{seconds}s" if seconds < 60 else f"{seconds // 60}m"


def duration(seconds):
    minutes, seconds = divmod(int(max(0, seconds)), 60)
    hours, minutes = divmod(minutes, 60)
    return f"{hours:02}:{minutes:02}:{seconds:02}"


class SystemStats:
    def __init__(self):
        self.previous = None
        self.last = 0
        self.text = "CPU -- | RAM -- | Temp --"

    def read(self, now):
        if now - self.last < 3:
            return self.text
        self.last = now
        cpu, memory, temp = "--", "--", "--"
        try:
            values = list(map(int, Path("/proc/stat").read_text().splitlines()[0].split()[1:9]))
            total, idle = sum(values), values[3] + values[4]
            if self.previous and total > self.previous[0]:
                cpu = f"{100 * (1 - (idle - self.previous[1]) / (total - self.previous[0])):.0f}%"
            self.previous = total, idle
            mem = {line.split(':')[0]: int(line.split()[1]) for line in Path("/proc/meminfo").read_text().splitlines()}
            memory = f"{(mem['MemTotal'] - mem['MemAvailable']) // 1024}/{mem['MemTotal'] // 1024} MiB"
        except (OSError, ValueError, KeyError, IndexError):
            pass
        try:
            temp = f"{int(Path('/sys/class/thermal/thermal_zone0/temp').read_text()) / 1000:.1f} C"
        except (OSError, ValueError):
            pass
        self.text = f"CPU {cpu} | RAM {memory} | Temp {temp}"
        return self.text


class HouseMap:
    """Room-level rendering of received measurements; never invent coordinates."""

    def __init__(self):
        self.selected = None
        self.last_filter = None
        self.move = 0

    def choose(self, devices, query):
        if query != self.last_filter:
            self.selected = None
            self.last_filter = query
        identifiers = [device.identifier for device in devices]
        if identifiers and (self.selected is None or self.move):
            index = identifiers.index(self.selected) if self.selected in identifiers else 0
            if self.selected in identifiers:
                index = (index + self.move) % len(identifiers)
            self.selected = identifiers[index]
        self.move = 0
        return next((device for device in devices if device.identifier == self.selected), None)

    @staticmethod
    def room(state, device, now):
        # During disconnects and expiration, the last room is not a current fix.
        return device.room if device.room in state.recent(device, now) else None

    # The supplied floor plan, rotated upright for a readable terminal layout.
    # Coordinates describe room outlines, never measured device positions.
    ROOM_LAYOUT = (
        ("office", 0, 0, 43, 26),
        ("bedroom", 0, 26, 43, 58),
        ("kitchen", 43, 0, 68, 58),
        ("cozy", 18, 58, 43, 92),
        ("garage", 75, 55, 100, 100),
    )

    def plan(self, state, devices, selected, width, height, now, minimal=False):
        cells = [[(" ", "") for _ in range(width)] for _ in range(height)]
        backgrounds = [["" for _ in range(width)] for _ in range(height)]
        edges = [[0 for _ in range(width)] for _ in range(height)]
        active_edges = set()
        left, right, bottom = 1, width - 2, height - 1
        selected_room = self.room(state, selected, now) if selected else None
        recent = state.recent(selected, now) if selected else {}

        def put(x, y, text, style="bright_white", limit=None):
            if not 0 <= y < height:
                return
            end = min(width, x + limit) if limit is not None else width
            for char in str(text):
                if unicodedata.combining(char):
                    continue
                span = 2 if unicodedata.east_asian_width(char) in ("W", "F") else 1
                if x + span > end:
                    break
                if x >= 0:
                    paint = style if " on " in style else style + backgrounds[y][x]
                    cells[y][x] = char, paint
                    if span == 2:
                        cells[y][x + 1] = "", paint
                x += span

        rectangles = []
        for room, u0, v0, u1, v1 in self.ROOM_LAYOUT:
            x0, x1 = (left + round((right - left) * u / 100) for u in (u0, u1))
            y0, y1 = (round(bottom * v / 100) for v in (v0, v1))
            rectangles.append((room, x0, y0, x1, y1))
            highlighted = room == selected_room
            background = " on green" if highlighted else " on bright_black"
            for y in range(y0 + 1, y1):
                for x in range(x0 + 1, x1):
                    backgrounds[y][x] = background
                    cells[y][x] = " ", "white" + background
            for y in (y0, y1):
                for x in range(x0, x1):
                    edges[y][x] |= 2
                    edges[y][x + 1] |= 8
                    if highlighted:
                        active_edges.update(((x, y), (x + 1, y)))
            for x in (x0, x1):
                for y in range(y0, y1):
                    edges[y][x] |= 4
                    edges[y + 1][x] |= 1
                    if highlighted:
                        active_edges.update(((x, y), (x, y + 1)))
        glyphs = {5: "│", 10: "─", 6: "┌", 12: "┐", 3: "└", 9: "┘",
                  7: "├", 13: "┤", 14: "┬", 11: "┴", 15: "┼"}
        for y, row in enumerate(edges):
            for x, connections in enumerate(row):
                if connections:
                    put(x, y, glyphs.get(connections, "·"), "bold green" if (x, y) in active_edges else "bright_black")

        for room, x0, y0, x1, y1 in rectangles:
            content_width, inner_height = x1 - x0 - 3, y1 - y0 - 1
            highlighted = room == selected_room

            def center(y, text, style="bright_white"):
                clipped = Text(safe_text(text, 96))
                clipped.truncate(max(1, content_width), overflow="crop")
                x = x0 + 1 + max(0, (x1 - x0 - 1 - cell_len(clipped.plain)) // 2)
                put(x, y, clipped.plain, style, content_width)

            center((y0 + y1) // 2 if minimal else y0 + 1, room.upper(), "black" if highlighted else "bold bright_white")
            if minimal:
                continue
            if inner_height < 2:
                continue
            node = state.nodes.get(room)
            health, health_style = node_label(state, node, now) if node else ("NO RECEIVER", "bright_white")
            if highlighted:
                label = safe_text(selected.name or selected.identifier, 48)
                details = [("[ " + label + " ]", "black on bright_green"), ("Estimated here", "black")]
                if inner_height >= 8:
                    details.append(("Seen " + age(selected.seen, now), "black"))
            elif not node:
                details = [("NO RECEIVER", "bright_white"), ("Unmonitored room", "bright_white")]
            elif health != "ONLINE":
                details = [(health, "bold white on red" if health == "OFFLINE" else "bright_yellow"),
                           ("Waiting for node" if health == "NO DATA" else "No live position", "bright_white")]
            elif selected and room in recent:
                measurement = recent[room]
                details = [("Signal detected", "bright_white"), (f"{measurement.rssi:.0f} dBm", "bright_yellow" if measurement.rssi < -65 else "bright_white"),
                           ("Located elsewhere", "bright_white")]
            else:
                details = [("No recent signal" if selected else "Receiver ready", "bright_white")]
            if inner_height <= 3:
                details = details[:1]
            start = max(y0 + 2, y0 + (inner_height - len(details)) // 2 + 1)
            for offset, (label, style) in enumerate(details):
                if start + offset < y1:
                    center(start + offset, label, style)

        result = Text(no_wrap=True, overflow="crop")
        for row_index, row in enumerate(cells):
            style, run = row[0][1], []
            for char, next_style in row:
                if next_style != style:
                    result.append("".join(run), style=style)
                    style, run = next_style, []
                run.append(char)
            result.append("".join(run), style=style)
            if row_index + 1 < height:
                result.append("\n")
        return result


    def render_floor(self, state, width, height, now, query):
        with state.lock:
            devices = [device for device in state.devices.values()
                       if query.casefold() in f"{device.identifier} {device.name} {device.room or 'away'}".casefold()]
            devices.sort(key=lambda device: (device.name or device.identifier).casefold())
            selected = self.choose(devices, query)
            frame = self.plan(state, devices, selected, width, height, now, minimal=True)
            if state.demo:
                # Explicit test input must never look like live presence.
                marker = "DEMO / SIMULATED"
                frame = Text(marker + frame.plain[len(marker):], style=frame.style) if height < 2 else frame
                if height >= 2:
                    offset = frame.plain.rfind("\n") + 1
                    frame.plain = frame.plain[:offset] + marker + frame.plain[offset + len(marker):]
                    frame.stylize("bold yellow", offset, offset + len(marker))
            return frame

    def render(self, state, width, height, now, query, editing=False):
        with state.lock:
            devices = [device for device in state.devices.values()
                       if query.casefold() in f"{device.identifier} {device.name} {device.room or 'away'}".casefold()]
            devices.sort(key=lambda device: (device.name or device.identifier).casefold())
            selected = self.choose(devices, query)
            room = self.room(state, selected, now) if selected else None
            heading = "ROOM MAP / DEMO INPUT" if state.demo else "ROOM PRESENCE MAP"
            if height < 22:
                return Panel(Text(f"{heading}\nUse at least 60 x 22 for the floor plan.\nh: back   q: quit"),
                             title="House map", border_style="bright_blue", box=box.SQUARE)
            selected_label = safe_text(selected.name or selected.identifier, 36) if selected else safe_text(query or self.selected or "waiting for detections", 36)
            node_height = 4 if height >= 34 else 0
            layout = Layout()
            sections = [Layout(name="header", size=4)]
            if node_height:
                sections.append(Layout(name="nodes", size=node_height))
            sections += [Layout(name="body"), Layout(name="footer", size=4)]
            layout.split_column(*sections)
            header = Table.grid(expand=True)
            header.add_column(ratio=3, no_wrap=True, overflow="ellipsis")
            header.add_column(ratio=2, justify="right", no_wrap=True, overflow="crop")
            title = Text(heading + "\n", "bold cyan")
            title.append(f"Following: {selected_label} | Room: {room or 'away / unknown'}", "white")
            connection = Text(f"MQTT {state.connection}\n", "green" if state.connected else "yellow")
            connection.append(f"Up {duration(now - state.started)}  |  RX {state.messages:,}", "dim")
            header.add_row(title, connection)
            layout["header"].update(Panel(header, title="[bold]ESPresense / HOME[/bold]", border_style="bright_blue", box=box.SQUARE))

            if node_height:
                cards = Table.grid(expand=True, padding=(0, 1))
                ordered = [entry[0] for entry in self.ROOM_LAYOUT if entry[0] in state.nodes]
                ordered += [name for name in state.nodes if name not in ordered]
                nodes = ordered[:max(1, (width - 4) // 22)]
                for _ in nodes:
                    cards.add_column(ratio=1)
                panels = []
                for name in nodes:
                    node = state.nodes[name]
                    label, style = node_label(state, node, now)
                    body = Text(label + "\n", style)
                    body.append(f"RX {node.detections:,}  |  {age(node.last_activity, now)}", "dim")
                    panels.append(Panel(body, title=Text(name.upper(), "bold white"), border_style="green" if name == room else "bright_black", box=box.SQUARE, padding=(0, 1)))
                cards.add_row(*panels)
                layout["nodes"].update(cards)

            sidebar = 30 if width >= 110 else 0
            gutter = 1 if sidebar else 0
            body_height = height - 8 - node_height
            plan = Panel(self.plan(state, devices, selected, width - sidebar - gutter - 4, body_height - 2, now),
                         title="Home floor plan", subtitle=Text("Green = estimated room", "green"),
                         border_style="bright_blue", box=box.SQUARE, padding=(0, 1))
            if sidebar:
                tracking = Text(selected_label + "\n", "bold white")
                tracking.append((selected.identifier if selected else "Waiting for device") + "\n\n", "dim")
                tracking.append(" " + (room.upper() if room else "AWAY / UNKNOWN") + " \n", "black on green" if room else "yellow")
                tracking.append("Last seen: " + (age(selected.seen, now) if selected else "--"), "white")
                recent = state.recent(selected, now) if selected else {}
                strongest = max(recent, key=lambda name: recent[name].rssi) if recent else None
                signals = Text(no_wrap=True, overflow="ellipsis")
                signal_rooms = sorted(selected.rooms, key=lambda name: (name != room, name != strongest, name)) if selected else []
                max_rooms = max(1, (body_height - 13) // 4)
                for name in signal_rooms[:max_rooms]:
                    measurement = recent.get(name)
                    if measurement:
                        signals.append(f"{safe_text(name.upper(), 12):12} {measurement.rssi:4.0f} dBm\n", "bold green" if name == strongest else "white")
                        signal_bar = bars(measurement.rssi, width=8)
                        signal_bar.style = "bright_yellow" if measurement.rssi < -65 else "green"
                        signals.append(signal_bar)
                        signals.append("  " + age(measurement.seen, now) + "\n", "dim")
                        signals.append(spark(measurement.history, width=23) + "\n\n", "cyan")
                    else:
                        health, health_style = node_label(state, state.nodes[name], now)
                        signals.append(safe_text(name.upper(), 16) + "\n", "white")
                        signals.append(("NO RECENT SIGNAL" if health == "ONLINE" else health) + "\n\n", health_style)
                if len(signal_rooms) > max_rooms:
                    signals.append(f"+{len(signal_rooms) - max_rooms} rooms in view 2\n", "dim")
                if not recent:
                    signals.append("Waiting for a fresh detection\n", "yellow")
                else:
                    signals.append("Strongest signal in green", "dim")
                side = Layout()
                side.split_column(Layout(Panel(tracking, title="TRACKING", border_style="bright_black", box=box.SQUARE), size=8),
                                  Layout(name="gap", size=1),
                                  Layout(Panel(signals, title="Received signals", border_style="bright_black", box=box.SQUARE)))
                side["gap"].update(Text(""))
                layout["body"].split_row(Layout(plan), Layout(Text(" "), size=gutter), Layout(side, size=sidebar))
            else:
                layout["body"].update(plan)
            mapped = {entry[0] for entry in self.ROOM_LAYOUT}
            unplaced = sum(self.room(state, device, now) not in mapped for device in devices)
            status = f"Filter: {safe_text(query) or '(all devices)'}{'_' if editing else ''} | Away / other: {unplaced}"
            if editing:
                status += " | Enter: done"
            controls = "f full screen   h back   1-4 views   n/p device   / filter   q quit"
            layout["footer"].update(Panel(Text(controls + "\n" + status, no_wrap=True, overflow="crop"),
                                          border_style="bright_black", box=box.SQUARE, padding=(0, 1)))
            return layout


class View:
    def __init__(self, tracked_device=""):
        self.mode, self.sort = "floor", "signal"
        self.filter, self.editing, self.active_only = public_id(tracked_device), False, False
        self.page = self.room_page = 0
        self.stats = SystemStats()
        self.house = HouseMap()
        self.house_return = ("devices", 0)
        self.floor_return = ("house", 0)

    def key(self, key):
        if self.editing:
            if key in ("\n", "\r", "\x1b"):
                self.editing = False
            elif key in ("\x7f", "\b"):
                self.filter = self.filter[:-1]
            elif key.isprintable() and len(self.filter) < 48:
                self.filter += key
            self.page = 0
            return True
        if key in ("q", "\x03"):
            return False
        if key in ("f", "F") or (key == "\x1b" and self.mode == "floor"):
            if self.mode == "floor":
                self.mode, self.page = self.floor_return
            else:
                self.floor_return = self.mode, self.page
                self.mode = "floor"
        elif key == "h" and self.mode == "floor":
            self.house_return = ("floor", self.page)
            self.mode = "house"
        elif key == "h" or (key == "\x1b" and self.mode == "house"):
            if self.mode == "house":
                self.mode, self.page = self.house_return
            else:
                self.house_return = self.mode, self.page
                self.mode = "house"
        elif key in ("v", "\t"):
            modes = ["devices", "rooms", "events", "nodes", "house"]
            next_mode = "devices" if self.mode == "floor" else modes[(modes.index(self.mode) + 1) % len(modes)]
            if next_mode == "house":
                self.house_return = self.mode, self.page
            self.mode = next_mode
            self.page = 0
        elif key in "1234":
            self.mode = ["devices", "rooms", "events", "nodes"][int(key) - 1]
            self.page = 0
        elif self.mode in ("house", "floor") and key in ("n", "p"):
            self.house.move += 1 if key == "n" else -1
        elif key == "s":
            sorts = ["signal", "name", "room", "seen"]
            self.sort = sorts[(sorts.index(self.sort) + 1) % len(sorts)]
        elif key == "/":
            if self.mode == "floor":
                self.mode = "house"
            self.editing = True
        elif key == "c":
            self.filter = ""
            self.page = 0
        elif key == "a":
            self.active_only = not self.active_only
        elif key == "n":
            self.page += 1
        elif key == "p":
            self.page = max(0, self.page - 1)
        elif key == "]":
            self.room_page += 1
        elif key == "[":
            self.room_page = max(0, self.room_page - 1)
        return True

    def render(self, state, width, height, now=None):
        now = time.monotonic() if now is None else now
        if width < 60 or height < 16:
            return Panel(Text("Terminal too small. Use at least 60 x 16.\nq: quit"), border_style="blue", box=box.SQUARE)
        if self.mode == "floor":
            return self.house.render_floor(state, width, height, now, self.filter)
        if self.mode == "house":
            return self.house.render(state, width, height, now, self.filter, self.editing)
        with state.lock:
            root = Layout()
            root.split_column(Layout(name="header", size=5), Layout(name="nodes", size=4),
                              Layout(name="body"), Layout(name="footer", size=4))
            color = "yellow" if state.demo else "green" if state.connected else "red"
            header = Text()
            header.append("ESP32 NODES", "bold white")
            header.append("  ── publish ──▶  ", "cyan")
            header.append("MOSQUITTO", "bold white")
            header.append("  ── deliver ──▶  ", "cyan")
            header.append("DASHBOARD\n", "bold white")
            header.append("DEMO / SIMULATED" if state.demo else f"MQTT {state.connection}", f"bold {color}")
            header.append(f"  | Up {duration(now - state.started)}  | Link {duration(now - state.connected_since) if state.connected_since else '--'}\n")
            header.append(self.stats.read(now), "dim")
            root["header"].update(Panel(header, title="[bold]ESPresense presence dashboard[/bold]", border_style="blue", box=box.SQUARE))
            rooms = list(state.nodes)
            room_count = max(1, (width - 4) // 23)
            room_pages = max(1, math.ceil(len(rooms) / room_count))
            self.room_page %= room_pages
            visible_rooms = rooms[self.room_page * room_count:(self.room_page + 1) * room_count]
            node_grid = Table.grid(expand=True, padding=(0, 1))
            for _ in visible_rooms:
                node_grid.add_column(ratio=1)
            labels = []
            for room in visible_rooms:
                node = state.nodes[room]
                status, status_style = node_label(state, node, now)
                labels.append(Text(f"{room}: {status}\nlast activity {age(node.last_activity, now)}", style=status_style))
            if labels:
                node_grid.add_row(*labels)
            root["nodes"].update(Panel(node_grid, title=f"Nodes · {self.room_page + 1}/{room_pages} · [ / ]", border_style="grey42", box=box.SQUARE))
            body_height = max(3, height - 13)
            event_height = min(7, body_height // 3) if body_height >= 18 and self.mode in ("devices", "rooms") else 0
            available = max(1, body_height - event_height - 6)
            table = Table(expand=True, box=None, padding=(0, 1), show_edge=False)
            for title in self.columns(width, visible_rooms):
                table.add_column(title, no_wrap=True, overflow="ellipsis")
            entries = self.rows(state, now, width, visible_rooms)
            pages = max(1, math.ceil(len(entries) / available))
            self.page = min(self.page, pages - 1)
            for row in entries[self.page * available:(self.page + 1) * available]:
                table.add_row(*row)
            if not entries:
                table.add_row(Text("Waiting for detections" if not self.filter else "No matches", style="dim"))
            title = f"{self.mode.title()} · {len(entries)} · sort {self.sort} · page {self.page + 1}/{pages}"
            main = Panel(table, title=title, border_style="cyan", box=box.SQUARE)
            if event_height:
                sub = Layout()
                sub.split_column(Layout(main), Layout(self.events_panel(state, event_height - 2), size=event_height))
                root["body"].update(sub)
            else:
                root["body"].update(main)
            controls = "f full screen h house 1-4 view / filter s sort a active n/p page q quit"
            details = f"RX {state.messages}  bad {state.invalid}  ignored {state.ignored}  cap {state.dropped}  * strongest recent"
            if self.filter or self.editing:
                details = f"Filter: {safe_text(self.filter)}{'_' if self.editing else ''}  (Enter done; c clear)"
            elif self.active_only:
                details += "  ACTIVE ONLY"
            root["footer"].update(Panel(Text(controls + "\n" + details, overflow="crop", no_wrap=True), border_style="grey42", padding=0, box=box.SQUARE))
            return root

    def columns(self, width, rooms):
        if self.mode == "events":
            return ["Time", "Event"]
        if self.mode == "nodes":
            return ["Node", "State", "Last activity", "Detections"]
        if self.mode == "rooms":
            return ["Device", *rooms, "Estimated room"]
        titles = ["Identifier", "Name", "Room", "RSSI", "~m", "Seen"]
        if width >= 100:
            titles += ["Signal", "History"]
        return titles

    def rows(self, state, now, width, rooms):
        if self.mode == "events":
            return [[Text(t, style="dim"), Text(e)] for t, e in state.events if self.filter.casefold() in e.casefold()]
        if self.mode == "nodes":
            return [[Text(n.room), Text(node_label(state, n, now)[0], style=node_label(state, n, now)[1]),
                     Text(age(n.last_activity, now)), Text(str(n.detections))]
                    for n in state.nodes.values() if self.filter.casefold() in n.room.casefold()]
        data = []
        for d in state.devices.values():
            recent = state.recent(d, now)
            best = max(recent, key=lambda r: recent[r].rssi) if recent else None
            if self.active_only and not recent:
                continue
            if self.filter.casefold() not in f"{d.identifier} {d.name} {d.room or 'away'}".casefold():
                continue
            data.append((d, recent, best))
        def order(item):
            d, recent, best = item
            return {"signal": -(recent[best].rssi if best else -200), "name": (d.name or d.identifier).casefold(),
                    "room": d.room or "zzzz", "seen": -d.seen}[self.sort]
        data.sort(key=order)
        rows = []
        for d, recent, best in data:
            if self.mode == "rooms":
                row = [Text(d.name or d.identifier)]
                for room in rooms:
                    m = recent.get(room)
                    row.append(Text(f"{'*' if room == best else ' '}{m.rssi:.0f} dBm {age(m.seen, now)}" if m else "--",
                                    style="bold green" if room == best else "dim"))
                row.append(Text(d.room or "away", style="cyan"))
            else:
                # RSSI/distance are from the strongest recent node, which may differ
                # from the hysteresis-held room. Mark its name explicitly in room view.
                m = recent.get(best)
                row = [Text(d.identifier, style="yellow"), Text(d.name or "--"),
                       Text(d.room or "away", style="cyan" if d.room else "dim"),
                       Text(f"{m.rssi:.0f}*" if m else "--", style="bold green" if m else "dim"),
                       Text(f"{m.distance:.1f}" if m and m.distance is not None else "--"), Text(age(d.seen, now))]
                if width >= 100:
                    row.extend([bars(m.rssi) if m else Text("--"), Text(spark(m.history) if m else "", style="cyan")])
            rows.append(row)
        return rows

    @staticmethod
    def events_panel(state, count):
        return Panel(Group(*(Text(f"{t}  {e}", no_wrap=True, overflow="ellipsis") for t, e in list(state.events)[:count])),
                     title="Recent detections / room transitions", border_style="grey42", box=box.SQUARE)


def demo_step(state, step):
    """Repeatable movement, jitter, an intermittent beacon and a node outage."""
    rng = random.Random(step)
    rooms = state.cfg["rooms"] or ["office", "bedroom", "kitchen"]
    devices = [("demo:phone", "Alex phone"), ("demo:watch", "Sam watch"),
               ("demo:tag", "Keys"), ("demo:sensor", "BLE sensor")]
    for i, room in enumerate(rooms):
        outage = room == "bedroom" and 75 <= step % 120 < 90
        state.ingest(f"espresense/rooms/{room}/status", b"offline" if outage else b"online")
        if outage:
            continue
        for j, (identifier, name) in enumerate(devices):
            if j == 2 and 50 <= step % 120 < 95:
                continue
            target = (step // 25 + j) % len(rooms) if j < 2 else j % len(rooms)
            rssi = (-49 if i == target else -78 - abs(i - target) * 3) + rng.uniform(-4, 4)
            payload = {"id": identifier, "name": name, "rssi": round(rssi, 1),
                       "distance": round(10 ** ((-59 - rssi) / 27), 2), "rssi@1m": -59, "int": 980}
            state.ingest(f"espresense/devices/{identifier}/{room}", json.dumps(payload).encode())


@contextmanager
def keyboard():
    previous = None
    try:
        if sys.stdin.isatty():
            previous = termios.tcgetattr(sys.stdin.fileno())
            tty.setcbreak(sys.stdin.fileno())
        yield
    finally:
        if previous is not None:
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, previous)


def main():
    parser = argparse.ArgumentParser(description="Standalone ESPresense terminal dashboard")
    parser.add_argument("--config", type=Path, default=BASE / "config.json")
    parser.add_argument("--demo", action="store_true", help="simulate locally; never connect or publish")
    parser.add_argument("--snapshot", action="store_true", help="print one bounded frame and exit")
    parser.add_argument("--duration", type=float, default=0, help="exit after this many seconds (0 = unlimited)")
    args = parser.parse_args()
    try:
        cfg = config_load(args.config if args.config.exists() else None)
        auth = None
        if not args.demo:
            auth_path = Path(cfg["mqtt"]["credentials_file"])
            if auth_path.stat().st_mode & 0o007:
                raise ValueError("Credentials file must not be world-readable")
            auth = json.loads(auth_path.read_text())
            if not all(isinstance(auth.get(k), str) and auth[k] for k in ("username", "password")):
                raise ValueError("Invalid credentials")
            REDACT.extend(auth.values())
    except (OSError, ValueError, TypeError):
        print("Configuration or credentials unavailable/invalid. Check private files and permissions.", file=sys.stderr)
        return 2
    state, view = State(cfg, args.demo), View(cfg["tracked_device"])
    console = Console()
    stop = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.set())
    network = MQTT(state, auth) if auth else None
    try:
        if network:
            network.start()
        if args.snapshot:
            if args.demo:
                for step in range(12):
                    demo_step(state, step)
            else:
                stop.wait(2)
            state.tick()
            console.print(view.render(state, console.size.width, console.size.height))
            return 0
        if not sys.stdin.isatty() or not sys.stdout.isatty():
            print("An interactive terminal is required (or use --snapshot).", file=sys.stderr)
            return 2
        # Linux VT: keep this dashboard's console unblanked; do not touch other VTs.
        if os.environ.get("TERM") == "linux":
            console.file.write("\x1b[9;0]")
        with keyboard(), Live(console=console, screen=True, auto_refresh=False, vertical_overflow="crop") as live:
            last_frame = last_demo = 0
            step = 0
            decoder = codecs.getincrementaldecoder("utf-8")(errors="ignore")
            while not stop.is_set():
                now = time.monotonic()
                if args.duration and now - state.started >= args.duration:
                    break
                if args.demo and now - last_demo >= 1:
                    demo_step(state, step)
                    step += 1
                    last_demo = now
                dirty = False
                ready, _, _ = select.select([sys.stdin], [], [], 0.1)
                if ready:
                    raw_key = os.read(sys.stdin.fileno(), 1)
                    if not raw_key:
                        break
                    key = decoder.decode(raw_key)
                    if key:
                        if not view.key(key):
                            break
                        dirty = True
                if dirty or now - last_frame >= cfg["refresh_seconds"]:
                    state.tick(now)
                    # One paint per second coalesces MQTT bursts and updates ages.
                    live.update(view.render(state, console.size.width, console.size.height, now), refresh=True)
                    last_frame = now
    except (OSError, RuntimeError, ValueError):
        print("Dashboard stopped after a runtime error; no telemetry or credentials logged.", file=sys.stderr)
        return 1
    finally:
        if network:
            network.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
