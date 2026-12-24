# Quick start: fresh Raspberry Pi OS Lite

Use Raspberry Pi OS Lite with a configured non-root user, SSH, LAN access and an HDMI display. The installer requires Debian/systemd and Python 3.10 or newer. Internet access is needed to download the project and missing packages; normal operation is fully local afterward.

## 1. Download and install

These commands install the project at `/opt/mqtt-esp32-sensors`. Run them from your normal user account:

```bash
sudo apt-get update
sudo apt-get install -y git
sudo install -d -o "$(id -un)" -g "$(id -gn)" /opt/mqtt-esp32-sensors
git clone https://github.com/4rji/mqtt-esp32-sensors.git /opt/mqtt-esp32-sensors
sudo /opt/mqtt-esp32-sensors/install.sh
```

Choose a password when prompted for each node: office, bedroom, kitchen and garage. The installer accepts passwords you choose; it does not generate long node passwords. Inputs are hidden. The dashboard's separate internal account is configured automatically.

The installer prints the broker LAN address and port. It starts Mosquitto and the dashboard immediately and enables both at boot. The full-screen house appears on `/dev/tty2`. SSH and `/dev/tty1` remain available.

If multiple interfaces exist, supply `--bind` with the Pi's intended LAN IPv4 address. A non-default broker port can be selected with `--port`. Existing services and package Mosquitto configuration are preserved.

## 2. Configure ESPresense

Use the Pi address printed by the installer, MQTT port `1883`, base topic `espresense` and the node's password. Use these exact room IDs and usernames:

| Room ID | Username |
| --- | --- |
| `office` | `node_office` |
| `kitchen` | `node_kitchen` |
| `garage` | `node_garage` |
| `bedroom` | `node_bedroom` |

Leave bedroom unused until you add that receiver. ESPresense publishes its topics automatically. Place receivers in their respective rooms and reserve the Pi address in DHCP.

## 3. Select your device

Press **1** to see received devices. Enroll a phone in ESPresense first if it needs a stable identity, then use the identifier shown in the detections. For example, if it appears as `phone:iphone`:

```bash
sudo /opt/mqtt-esp32-sensors/install.sh --track 'phone:iphone'
```

The map highlights the estimated room in green. Press **f** to switch between the clean floor plan and the detailed dashboard. Press **/** to filter temporarily; **c** clears the filter and **n/p** select a device on the map.

## 4. Verify

```bash
systemctl is-active espresense-mqtt.service espresense-dashboard.service
```

Both should report `active`. Press **4** in the dashboard and confirm that each installed receiver reports fresh activity. Run a separate view over SSH with:

```bash
python3 /opt/mqtt-esp32-sensors/dashboard.py
```

If the installer created a virtual environment, use `/opt/mqtt-esp32-sensors/.venv/bin/python` in place of `python3`.

See [README.md](README.md) for screenshots, all keyboard controls, password changes, additional nodes, configuration and troubleshooting.

## Optional: use the native macOS client

On a Mac with Apple's Command Line Tools installed, build the native app from your checkout. Using the same example checkout path:

```bash
/opt/mqtt-esp32-sensors/macOS/build.sh
open '/opt/mqtt-esp32-sensors/macOS/build/ESPresense Dashboard.app'
```

In **Settings**, enter the Pi broker address, port and read-only dashboard account credentials, then click **Save & Connect**. Choose your phone from the detections to follow it. Settings are saved locally by the app; Keychain is not used. Close the window to keep the room name in the menu bar, or choose **Quit** from that menu to stop the app. The Linux installer is not needed on the Mac.
