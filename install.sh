#!/bin/bash
# Install native packages, then provision this project's dedicated services.
set -euo pipefail
PROJECT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
usage() {
    cat <<'HELP'
Usage: install.sh [--user USER] [--bind LAN_IPV4] [--port PORT] [--tty 2..6]
                  [--add-node ROOM] [--track DEVICE_ID] [--credentials-file ABS_PATH]

Run with sudo from a normal user account. Default: LAN IPv4, MQTT 1883, tty2.
New node passwords are prompted without echo. Existing passwords are preserved.
An optional private JSON credential file (mode 0600) supports unattended setup.
--track changes the selected device. --add-node creates an additional account.
HELP
}
for option in "$@"; do
    if [[ "$option" == --help || "$option" == -h ]]; then usage; exit 0; fi
done
TARGET_USER=${SUDO_USER:-}
BIND_ADDRESS=""
BROKER_PORT=""
DASHBOARD_TTY=2
EXTRA=()
ARGS=("$@")
while (($#)); do
    [[ $# -ge 2 && -n "$2" ]] || { echo "Missing value for $1" >&2; exit 2; }
    case "$1" in
        --user) TARGET_USER=$2 ;;
        --bind) BIND_ADDRESS=$2 ;;
        --port) BROKER_PORT=$2 ;;
        --tty) DASHBOARD_TTY=$2 ;;
        --add-node|--track|--credentials-file) EXTRA+=("$1" "$2") ;;
        *) usage >&2; exit 2 ;;
    esac
    shift 2
done
[[ $(uname -s) == Linux && -f /etc/debian_version ]] || { echo 'Debian-based Linux is required.' >&2; exit 2; }
if [[ ${EUID} != 0 ]]; then
    exec sudo -- "$PROJECT/install.sh" "${ARGS[@]}"
fi
[[ -n "$TARGET_USER" && "$TARGET_USER" != root ]] || { echo 'Specify the non-root owner with --user.' >&2; exit 2; }
[[ "$DASHBOARD_TTY" =~ ^[2-6]$ ]] || { echo 'Select --tty 2 through 6.' >&2; exit 2; }
id "$TARGET_USER" >/dev/null
# Repeated installation uses the existing endpoint, including a non-default port.
if [[ -f "$PROJECT/config.json" ]]; then
    if [[ -z "$BIND_ADDRESS" ]]; then
        BIND_ADDRESS=$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["mqtt"]["host"])' "$PROJECT/config.json")
    fi
    if [[ -z "$BROKER_PORT" ]]; then
        BROKER_PORT=$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["mqtt"]["port"])' "$PROJECT/config.json")
    fi
fi
BROKER_PORT=${BROKER_PORT:-1883}
[[ "$BROKER_PORT" =~ ^[0-9]{4,5}$ ]] && ((10#$BROKER_PORT >= 1024 && 10#$BROKER_PORT <= 65535)) || { echo 'Select a port from 1024 to 65535.' >&2; exit 2; }
if [[ -z "$BIND_ADDRESS" ]]; then
    INTERFACE=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
    [[ -n "$INTERFACE" ]] || { echo 'No default interface; specify --bind LAN_IPV4.' >&2; exit 2; }
    BIND_ADDRESS=$(ip -o -4 address show dev "$INTERFACE" scope global | awk 'NR==1 {split($4,addr,"/"); print addr[1]}')
fi
# Do not replace an existing package broker, even if its package was removed.
BROKER_EXISTED=0
if [[ -d /etc/mosquitto ]] || systemctl is-active --quiet mosquitto.service; then
    BROKER_EXISTED=1
fi
MISSING=()
for package in python3 python3-rich python3-paho-mqtt mosquitto kbd psmisc; do
    if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'install ok installed'; then
        MISSING+=("$package")
    fi
done
if ((${#MISSING[@]})); then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${MISSING[@]}"
fi
# The fresh package default has no devices/configuration. Use our dedicated unit.
if [[ "$BROKER_EXISTED" == 0 ]]; then
    systemctl disable --now mosquitto.service
fi
[[ -c "/dev/tty$DASHBOARD_TTY" ]] || { echo 'The requested Linux virtual console does not exist.' >&2; exit 2; }
if ! systemctl is-active --quiet espresense-dashboard.service && fuser "/dev/tty$DASHBOARD_TTY" >/dev/null 2>&1; then
    echo 'Requested virtual terminal is occupied. Select an unused --tty.' >&2; exit 2
fi
compatible() {
    "$1" -c 'import sys; assert sys.version_info >= (3,10); import paho.mqtt.client as m; from rich.live import Live; assert hasattr(m, "CallbackAPIVersion")' 2>/dev/null
}
PYTHON=/usr/bin/python3
"$PYTHON" -c 'import sys; sys.exit(0 if sys.version_info >= (3,10) else 1)' || { echo 'Python 3.10 or newer is required.' >&2; exit 2; }
if ! compatible "$PYTHON"; then
    if ! compatible "$PROJECT/.venv/bin/python"; then
        if ! dpkg-query -W -f='${Status}' python3-venv 2>/dev/null | grep -q 'install ok installed'; then
            apt-get update -qq
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3-venv
        fi
        /usr/bin/python3 -m venv "$PROJECT/.venv"
        "$PROJECT/.venv/bin/pip" install --disable-pip-version-check -r "$PROJECT/requirements.txt"
    fi
    PYTHON="$PROJECT/.venv/bin/python"
fi
# Validate application behavior before changing dedicated broker configuration.
runuser -u "$TARGET_USER" -- env PYTHONDONTWRITEBYTECODE=1 "$PYTHON" -m unittest discover -s "$PROJECT/tests" -v
/usr/bin/python3 "$PROJECT/scripts/provision.py" --project "$PROJECT" --user "$TARGET_USER" \
    --bind "$BIND_ADDRESS" --port "$BROKER_PORT" --tty "$DASHBOARD_TTY" --python "$PYTHON" "${EXTRA[@]}"
systemctl is-active espresense-mqtt.service espresense-dashboard.service
