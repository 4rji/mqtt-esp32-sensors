# ESPresense Dashboard

A lightweight Bluetooth presence dashboard for a Raspberry Pi 3 running Raspberry Pi OS Lite. ESP32 receivers publish ESPresense telemetry to a native Mosquitto broker; one Python process renders the house and device activity directly on the HDMI terminal or over SSH.

The default view is a full-screen floor plan. Only room names appear inside the rooms, and the estimated room of the selected device turns green. Press **f** to see the detailed dashboard.

## Screenshots

### Full-screen floor plan

![ESPresense full-screen floor plan](full-screen.png)

### Detailed dashboard

![ESPresense terminal dashboard with room layout, receiver status and signal comparison](dashboard.png)

The supplied screenshot shows the detailed view. The default full-screen view hides the telemetry panels and room details.

### Previous dashboard design

![Previous ESPresense dashboard design](dashboard-old.png)

### Floor plan reference

<img src="map.png" alt="Original house floor plan with office, bedroom, kitchen, cozy and detached garage" width="60%">

The terminal map adapts this reference into an upright layout with a detached garage. It estimates a room, not an exact position within the house.

## Quick start

Follow [QUICKSTART.md](QUICKSTART.md) for a fresh installation. Run the installer from the directory where the project will remain; it configures both services to start automatically.

Examples throughout this guide use the absolute installation path `/opt/mqtt-esp32-sensors`. Installing in an ordinary user's home directory also works. The installer resolves the actual path and uses it in the service definition.

## Native macOS app

The repository also includes a standalone SwiftUI/AppKit client for macOS 13 or later. It connects directly to the same MQTT broker and does not require Python or a broker on the Mac. It uses only Apple system frameworks, with no third-party package dependencies.

Build it with Apple's Command Line Tools or Xcode. Using the example checkout path:

```bash
/opt/mqtt-esp32-sensors/build.sh
open '/opt/mqtt-esp32-sensors/macOS/build/ESPresense Dashboard.app'
```

Open **Settings** and enter the broker hostname/IP, port, username and password. Use the read-only dashboard MQTT account rather than a receiver account. Enable TLS only when connecting to a TLS-enabled broker; certificate validation uses the system trust store. Save and connect, then choose a detected device or enter its stable identifier.

The native window opens on **Home**, with an expansive architectural floor plan, room-colored presence, nearby signal history and a compact receiver strip. Top navigation switches between **Home**, **Devices**, **Receivers** and **Activity**. The drawing preserves the original room layout, with schematic furniture, walls and doorways; it is not a measured floor plan. Only room names appear inside the drawing. The surrounding interface follows the Mac's light or dark appearance. Connection and tracking settings live in a separate window, opened with **Command-comma** or the sliders button.

Press **F** (outside text fields), **Shift-Command-F**, or the map's expand button to show only the floor plan. Closing the window keeps MQTT running and shows the selected device's current room in the macOS menu bar. Click that menu to reopen the dashboard, change settings, connect/disconnect or quit. A disconnected broker displays **Offline**; a selected device without a fresh room displays **Away**. The app does not claim an exact position within a room.

If macOS blocks the connection, enable **ESPresense Dashboard** in **System Settings → Privacy & Security → Local Network**. The app detects local-network permission failures, shows guidance, and retries after permission is granted. See [Apple's local network access instructions](https://support.apple.com/guide/mac-help/mchla4f49138/mac).

Connection settings, including the password, are saved in the app's own local Application Support directory, not in Keychain or the application bundle. The directory is restricted to its owner (0700), and the settings JSON file is restricted to its owner (0600). The password is stored as plain text in that private file and is never included in the UI's telemetry, logs or repository. The Settings password field is masked. Closing the window is different from quitting; automatic connection happens when the app is launched, and no login item is installed.

The Swift code ports the Python estimator's smoothing, expiration, hysteresis and bounded history. Its MQTT subscriber supports authenticated MQTT 3.1.1 over TCP/TLS, QoS 0/1 reception, keepalive, reconnect and resubscription. It only subscribes to the three dashboard streams and never reads enrollment configuration. The packaged app is locally ad-hoc signed; distribution with Developer ID signing/notarization is a separate step.

Swift Testing unit tests (Swift 6 or newer), a local MQTT fixture and the private-stdin MQTT integration probe are included. To run unit tests from the example checkout:

```bash
swift test --package-path /opt/mqtt-esp32-sensors/macOS --disable-xctest
```

## iPhone app

The `iOS` directory contains a simpler SwiftUI companion for **iPhone with iOS 17 or later**: a room-colored floor plan, current room, device picker, receiver status and a small signal comparison. Tap the expand button for a map-only view. Connection settings stay in a separate sheet. It uses the same `PresenceCore` library and floor-plan source as the Mac app, without third-party dependencies or a separate backend.

Open `/opt/mqtt-esp32-sensors/iOS/ESPresense.xcodeproj` in full Xcode, choose the **ESPresense** scheme and an iPhone simulator or your connected iPhone. For a physical phone, select your signing team and a unique bundle identifier in **Signing & Capabilities**. Xcode manages development signing; Command Line Tools alone cannot build iOS apps. See [Apple's device setup instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices).

For an unsigned simulator build, using the same example checkout path:

```bash
/opt/mqtt-esp32-sensors/iOS/build.sh
```

The script also accepts `device release` for an unsigned device build; that output cannot be installed until it is signed. The root build script continues to build the Mac app.

In the iPhone app, enter the reachable MQTT server address, port, dashboard username and password. Allow Local Network access when prompted. Select a detected phone or beacon, or enter its stable device ID and friendly name. The app does not enroll devices or make the iPhone advertise as a beacon.

| Connection | Server settings |
| --- | --- |
| Home Wi-Fi | Pi LAN IP, current MQTT port (normally 1883), dashboard credentials |
| VPN | Connect the VPN on the iPhone first. Use the same LAN IP when the VPN routes to that subnet, or another address on which the broker actually listens. Keep the same port and credentials. |
| Remote/cloud broker | Reachable hostname, TLS enabled, the broker's TLS port (commonly 8883), and a read-only subscriber account. The ESP32 nodes must publish there, or an explicitly configured broker bridge must forward their telemetry. |

The app supports MQTT 3.1.1 over TCP/TLS, including normal certificate validation; it does not accept WebSocket URLs. The address field takes a hostname or IP without `mqtt://` or `https://`. Changing an address alone does not configure VPN routes, broker listeners, cloud forwarding or a bridge. No server configuration, firewall rule, internet exposure or cloud account is created by this app. Use the VPN for the existing unencrypted LAN listener; a public remote endpoint needs authenticated TLS.

Unlike the Mac menu bar app, the iPhone client closes MQTT in the background and reconnects on return. Old presence is cleared, and the map waits for fresh telemetry. There is no background monitoring, push notification service or cloud history. This follows [Apple's scene lifecycle](https://developer.apple.com/documentation/swiftui/scenephase/background).

Credentials are saved inside the app's sandbox, **not Keychain**. The settings file uses iOS complete file protection, owner-only permissions and exclusion from device backups. Removing the app removes its settings; reinstalling requires entering them again. On-device storage, permissions and VPN routing still require verification on a real iPhone.

The shared Swift tests include foreground/background transitions, manual disconnect, fresh-data requirements after resume, device selection, expiry and endpoint validation. The existing MQTT integration fixture exercises the reused transport on macOS. These checks do not replace an iOS SDK build and a physical-device test.

## Features

- Full-screen floor plan, detailed house view, devices, room comparisons, events and receiver status.
- Device identifier, alias, smoothed RSSI, reported distance, last seen, room and signal history.
- Strongest recent receiver highlighted independently of the hysteresis-approved room.
- MQTT connection status, uptime, CPU, memory and system temperature in detailed views.
- Explicit ONLINE, OFFLINE and NO DATA receiver states; weak signals use yellow.
- Automatic node discovery, bounded memory, malformed-message handling and automatic reconnection.
- Configurable aliases, device allowlist and selected device.
- Separate authenticated MQTT accounts with topic restrictions. Credentials and enrollment keys are excluded from the interface and application logs.
- Offline operation after installation, with no database for presence history.

The Raspberry Pi runtime uses Python 3.10+, Paho MQTT 2.x and Rich. It does not require a desktop, X11, a browser, Docker, Home Assistant or a cloud service. The Linux installer prefers Debian packages and creates a private virtual environment only when the packaged Python dependencies are incompatible.

## ESP32 MQTT settings

Use these settings on every ESPresense node:

| Setting | Value |
| --- | --- |
| MQTT server | The Raspberry Pi LAN IPv4 address printed by the installer |
| MQTT port | `1883`, unless changed with `--port` |
| MQTT TLS | Off for this private LAN listener |
| Base topic | `espresense` |
| MQTT password | The password you chose for that node during installation |

| Receiver room ID | MQTT username |
| --- | --- |
| `office` | `node_office` |
| `kitchen` | `node_kitchen` |
| `garage` | `node_garage` |
| `bedroom` | `node_bedroom` |

Room IDs must match exactly, in lowercase. The bedroom account can remain unused until that receiver is installed. `cozy` is present on the floor plan but does not have a receiver by default.

ESPresense publishes detections automatically; you do not manually create a topic for each device. The dashboard subscribes to:

```text
espresense/devices/+/+
espresense/rooms/+/status
espresense/rooms/+/telemetry
```

A typical detection topic is `espresense/devices/phone:iphone/office`, with a JSON object containing `rssi` and optional `distance`, `name`, `id`, and other ESPresense fields. Topic segments identify the device and room. Status and telemetry messages also update receiver health. See the [official MQTT documentation](https://espresense.com/configuration/mqtt/) for firmware topic details.

The dashboard account can only read those three streams. Each node can publish its own room's detections and status, and exchange retained device enrollment configuration under `espresense/settings/+/config`. The dashboard cannot read enrollment configuration. The dedicated broker keeps retained enrollment state under `/var/lib/espresense-mqtt`; presence measurements remain in RAM.

Use a DHCP reservation for the Pi. The broker binds to the selected LAN address, requires authentication and does not configure internet forwarding. This listener uses unencrypted MQTT on the local network.

## Select a phone or beacon

Enroll devices that need a stable identity using the [official ESPresense enrollment guide](https://espresense.com/guides/enrolling-devices/). A generic Apple detection is not necessarily a unique phone identity. Use the named identifier actually received after enrollment, such as `phone:iphone`.

Press **1** to inspect detections, **/** to filter, **Enter** to finish and **f** to return to the floor plan. With an empty filter, **n** and **p** select a device on the map. To persist a selected identifier:

```bash
sudo /opt/mqtt-esp32-sensors/install.sh --track 'phone:iphone'
```

This preserves existing passwords and updates the dashboard configuration. An unavailable or stale tracked device produces no green room; the map does not invent a position.

## Keyboard controls

| Key | Action |
| --- | --- |
| `f` | Toggle the clean full-screen floor plan; this is the startup view |
| `h` | Toggle the detailed house view |
| `1` / `2` / `3` / `4` | Devices / room comparison / events / nodes |
| `v` or Tab | Cycle detailed views |
| `/`, Enter | Edit and apply a name or identifier filter |
| `c` | Clear the filter |
| `s` | Cycle signal, name, room and last-seen sorting |
| `a` | Toggle active devices only |
| `n` / `p` | Next / previous map device, or telemetry page |
| `[` / `]` | Previous / next group of rooms in comparison view |
| Esc | Leave filter editing or return from a map view |
| `q` or Ctrl+C | Quit and restore the terminal |

Use a terminal of at least 60 columns by 16 rows; larger terminals show more detail. These controls work with a keyboard over HDMI or SSH. Touch input is not required.

## Configuration and room estimation

The installer creates `/opt/mqtt-esp32-sensors/config.json` from `/opt/mqtt-esp32-sensors/config.example.json`. The generated runtime configuration is excluded from Git. Merge changes into its existing keys, for example:

```json
{
  "tracked_device": "phone:iphone",
  "aliases": {"phone:iphone": "My phone"},
  "allowlist": ["phone:iphone", "iBeacon:*"],
  "presence": {
    "alpha": 0.35,
    "stale_seconds": 30,
    "node_timeout": 120,
    "hysteresis_db": 6,
    "hold_seconds": 8
  }
}
```

An empty allowlist accepts all device IDs. Patterns match public device identifiers, not aliases. An empty `tracked_device` lets you select any detected device. Restart the dashboard after editing the file.

RSSI uses an exponential moving average. A challenger must exceed the current room by the configured margin for the hold period, with fresh observations. Expired measurements and offline nodes stop contributing. The default limits are 256 devices, 32 receivers, 32 samples per device/receiver and 80 events; inactive devices expire after ten minutes. The UI refreshes once per second.

Distance is an ESPresense estimate, not a measured coordinate. Place receivers in their actual rooms: co-located receivers cannot provide useful room discrimination. The five map rectangles are defined by `HouseMap.ROOM_LAYOUT` in `/opt/mqtt-esp32-sensors/dashboard.py`. Newly discovered rooms appear in telemetry views; adding another map rectangle requires editing that layout.

To authorize an additional receiver:

```bash
sudo /opt/mqtt-esp32-sensors/install.sh --add-node hallway
```

Use room `hallway`, account `node_hallway` and the password entered at the prompt. Existing accounts and password hashes are preserved.

## Installation and services

The installer supports Debian-based systems with systemd and a Linux virtual console. It installs only missing packages, validates the application, creates dedicated configuration and enables:

- `espresense-mqtt.service`: native Mosquitto, memory limit 64 MB.
- `espresense-dashboard.service`: terminal dashboard, memory limit 128 MB, default `/dev/tty2`.

`/dev/tty1` and SSH remain available for administration. The installer masks the login prompt only on the chosen dashboard terminal. Use Ctrl+Alt+F1 for the administrative console and Ctrl+Alt+F2 to return to the default dashboard console.

The installer does not edit `/etc/mosquitto`. On a fresh machine it stops the newly installed, unused package-default broker and starts the dedicated instance. A pre-existing broker is preserved; if it occupies the selected address and port, choose another port with `--port`.

Supported options are `--user`, `--bind`, `--port`, `--tty`, `--add-node`, `--track` and `--credentials-file`. Run `/opt/mqtt-esp32-sensors/install.sh --help` for their syntax. Existing configuration is preserved, changed managed files receive timestamped backups, and reruns reuse the saved endpoint and passwords. Keep the same `--tty` when rerunning an installation that uses a non-default terminal.

Managed configuration lives under `/etc/espresense-dashboard`. The generated units are `/etc/systemd/system/espresense-mqtt.service` and `/etc/systemd/system/espresense-dashboard.service`. Initial private account details are stored in `/opt/mqtt-esp32-sensors/private/mqtt-credentials.json` with mode `0600`; the dashboard reads `/etc/espresense-dashboard/dashboard-auth.json` with mode `0640`.

For unattended setup, `--credentials-file` accepts an absolute path to a mode-0600 JSON file containing `dashboard` and `nodes` objects. Each account must have `username` and `password`; node keys are room IDs and usernames must be `node_ROOM`. Include every configured room. The import is used only when there is no existing private credential file. Never commit that file.

To change a node password interactively, without putting it in shell history:

```bash
sudo mosquitto_passwd /etc/espresense-dashboard/passwd node_garage
sudo systemctl reload espresense-mqtt.service
```

Update that node's MQTT password as well. Existing broker hashes survive installer reruns. The initial private account record is not automatically updated by this direct password change; do not use it as a current password inventory afterward. Do not change the dashboard account this way without also updating its private authentication file.

Check services or launch a separate SSH session:

```bash
systemctl status espresense-mqtt.service espresense-dashboard.service
python3 /opt/mqtt-esp32-sensors/dashboard.py
```

If the installer created a virtual environment, use `/opt/mqtt-esp32-sensors/.venv/bin/python` instead of `python3`. Run manually as the installation owner so the private authentication file is readable. The SSH view and physical dashboard can run at the same time.

After pulling source updates, rerun the installer for dependency/configuration checks and restart the dashboard to load the new code:

```bash
sudo /opt/mqtt-esp32-sensors/install.sh
sudo systemctl restart espresense-dashboard.service
```

## Troubleshooting

- No MQTT connection: check the Pi's LAN address, configured port, node username/password and matching room ID. Use `ss -ltn` and `journalctl -u espresense-mqtt.service -n 30 --no-pager` to inspect the listener and broker errors.
- Gray map: press **f** or **1** to inspect the connection and selected device. A device must have a fresh detection from a mapped room to highlight it.
- A receiver is OFFLINE: inspect its power/network and last activity. A weak RSSI value alone does not mean it is disconnected.
- One receiver does not recognize an enrolled phone: check that it shares the same broker and enrollment configuration. Restart the affected ESP32 after enrollment if it continues reporting the old generic identity. Do not paste enrollment keys into logs or issue reports.
- Pi address changed: update the `mqtt.host` value in `/opt/mqtt-esp32-sensors/config.json`, then rerun the installer with `--bind` set to the new address. Existing passwords are retained.
- Display issue: inspect `journalctl -u espresense-dashboard.service -n 30 --no-pager`; verify that the chosen terminal is unused and the HDMI display is selected. The detailed view contains diagnostics intentionally hidden in full-screen mode.

## Development and verification

Unit tests cover payload validation, smoothing, hysteresis, expiration, limits, rendering, controls, redaction and credential/ACL validation. Integration tests exercise a pseudo-terminal and isolated native MQTT brokers. They do not require real ESP32 hardware.

After installing dependencies, with the project at the example path:

```bash
python3 -m unittest discover -s /opt/mqtt-esp32-sensors/tests -v
python3 /opt/mqtt-esp32-sensors/tests/terminal_integration.py
sudo python3 /opt/mqtt-esp32-sensors/tests/mqtt_integration.py
```

Use the virtual-environment interpreter for these commands if one was created. For provisioning verification, run `/opt/mqtt-esp32-sensors/tests/install_integration.py` with root privileges, `--user` set to an existing non-root account and `--bind` set to an assigned private LAN IPv4 address. It generates everything under a temporary directory, records service operations instead of executing them, verifies unit syntax, and runs a temporary broker with real authentication and ACL checks. It does not test an OS reinstall or reboot.

The optional `--demo` argument on `/opt/mqtt-esp32-sensors/dashboard.py` generates clearly labeled local test telemetry and never connects to MQTT. Installed services always use live data; there is no animated demonstration mode in the live map.

## Attribution

The terminal colors, panels and sparkline conventions reuse ideas and code from [MQTT-power-location-Dashboard](https://github.com/4rji/MQTT-power-location-Dashboard), including its `gps_dashboard.py` and `exemple_power.py` reference implementations. This is a separate project; the original repository is not modified.
