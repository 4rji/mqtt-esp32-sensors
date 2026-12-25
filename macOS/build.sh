#!/bin/bash
# Build a standalone native app with Command Line Tools; full Xcode is optional.
set -euo pipefail
PROJECT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    printf 'Usage: %s [release|debug]\nDefault: release.\nOutput: %s\n' "$PROJECT/build.sh" "$PROJECT/build/ESPresense Dashboard.app"
    exit 0
fi
[[ $(uname -s) == Darwin ]] || { echo 'This app requires macOS.' >&2; exit 2; }
MODE=${1:-release}
[[ "$MODE" == release || "$MODE" == debug ]] || { printf 'Usage: %s [release|debug]\n' "$PROJECT/build.sh" >&2; exit 2; }
ICON_SOURCE="$PROJECT/Resources/AppIcon.png"
[[ -f "$ICON_SOURCE" ]] || { printf 'Missing app icon: %s\n' "$ICON_SOURCE" >&2; exit 2; }
swift build --package-path "$PROJECT" -c "$MODE" --product ESPresenseDashboard
BIN=$(swift build --package-path "$PROJECT" -c "$MODE" --show-bin-path)
APP="$PROJECT/build/ESPresense Dashboard.app"
ICONSET="$PROJECT/build/AppIcon.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONSET"
# Package every standard and Retina size using tools included with macOS.
for SIZE in 16 32 128 256 512; do
    /usr/bin/sips -z "$SIZE" "$SIZE" "$ICON_SOURCE" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
    RETINA=$((SIZE * 2))
    /usr/bin/sips -z "$RETINA" "$RETINA" "$ICON_SOURCE" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
/usr/bin/iconutil --convert icns --output "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
# Replace the executable atomically, so an already-running app keeps its inode.
STAGED_EXECUTABLE=$(mktemp "$APP/Contents/MacOS/.ESPresenseDashboard.XXXXXX")
trap 'rm -f -- "$STAGED_EXECUTABLE"' EXIT
cp "$BIN/ESPresenseDashboard" "$STAGED_EXECUTABLE"
chmod 755 "$STAGED_EXECUTABLE"
mv -f "$STAGED_EXECUTABLE" "$APP/Contents/MacOS/ESPresenseDashboard"
cp "$PROJECT/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier io.github.4rji.ESPresenseDashboard "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
printf 'Built app: %s\n' "$APP"
