#!/bin/bash
# Build a standalone native app with Command Line Tools; full Xcode is optional.
set -euo pipefail
PROJECT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
[[ $(uname -s) == Darwin ]] || { echo 'This app requires macOS.' >&2; exit 2; }
MODE=${1:-release}
[[ "$MODE" == release || "$MODE" == debug ]] || { echo 'Usage: build.sh [release|debug]' >&2; exit 2; }
swift build --package-path "$PROJECT" -c "$MODE" --product ESPresenseDashboard
BIN=$(swift build --package-path "$PROJECT" -c "$MODE" --show-bin-path)
APP="$PROJECT/build/ESPresense Dashboard.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/ESPresenseDashboard" "$APP/Contents/MacOS/ESPresenseDashboard"
cp "$PROJECT/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier io.github.4rji.ESPresenseDashboard "$APP"
printf 'Built app: %s\n' "$APP"
