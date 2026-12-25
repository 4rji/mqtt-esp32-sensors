#!/bin/bash
# Build an unsigned iPhone or simulator app; installation on a phone requires Xcode signing.
set -euo pipefail
PROJECT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
usage() {
    printf 'Usage: %s [simulator|device] [debug|release]\nDefault: simulator debug. Requires full Xcode and its iOS SDK.\nDevice output is unsigned; use Xcode with your signing team to install it.\n' "$PROJECT_DIR/build.sh"
}
if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
[[ $(uname -s) == Darwin ]] || { echo 'Building the iPhone app requires macOS and Xcode.' >&2; exit 2; }
TARGET=${1:-simulator}
MODE=${2:-debug}
[[ $# -le 2 && ( "$TARGET" == simulator || "$TARGET" == device ) && ( "$MODE" == debug || "$MODE" == release ) ]] || { usage >&2; exit 2; }
# Respect an explicit toolchain or the system selection. When only Command Line
# Tools are selected, find a full Xcode installation without changing xcode-select.
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! /usr/bin/xcodebuild -version >/dev/null 2>&1; then
    while IFS= read -r XCODE_APP; do
        XCODE_DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
        if [[ -x "$XCODE_DEVELOPER_DIR/usr/bin/xcodebuild" ]] && \
            DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" /usr/bin/xcodebuild -version >/dev/null 2>&1; then
            export DEVELOPER_DIR="$XCODE_DEVELOPER_DIR"
            printf 'Using Xcode: %s\n' "$DEVELOPER_DIR"
            break
        fi
    done < <(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' | /usr/bin/sort)
fi
if ! xcrun --find xcodebuild >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
    echo 'Full Xcode is required. Command Line Tools alone do not include the iOS SDK.' >&2
    echo 'After installing Xcode, select it with DEVELOPER_DIR or xcode-select, then build again.' >&2
    exit 2
fi
if [[ "$TARGET" == simulator ]]; then
    SDK=iphonesimulator
    DESTINATION='generic/platform=iOS Simulator'
else
    SDK=iphoneos
    DESTINATION='generic/platform=iOS'
fi
if ! xcrun --sdk "$SDK" --show-sdk-path >/dev/null 2>&1; then
    echo 'The selected Xcode installation does not have the required iOS SDK.' >&2
    exit 2
fi
if [[ "$MODE" == release ]]; then CONFIGURATION=Release; else CONFIGURATION=Debug; fi
xcodebuild -project "$PROJECT_DIR/ESPresense.xcodeproj" -scheme ESPresense \
    -configuration "$CONFIGURATION" -destination "$DESTINATION" \
    -derivedDataPath "$PROJECT_DIR/build" CODE_SIGNING_ALLOWED=NO build
printf 'Built unsigned app: %s\n' "$PROJECT_DIR/build/Build/Products/$CONFIGURATION-$SDK/ESPresense.app"
