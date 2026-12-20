#!/usr/bin/env bash
# Builds the SwiftPM executable and assembles a runnable Knot.app bundle.
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"
SWIFT="${SWIFT:-swift}"
BUILD_FLAGS="${BUILD_FLAGS:---build-system native}"
SELECTED_DEV="$(xcode-select -p 2>/dev/null || true)"
XCODE_APP="${SELECTED_DEV%/Contents/Developer}"
SELECTED_PLUGIN_DIR="$XCODE_APP/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
if [[ -z "${XCODE_APP}" || ! -d "${SELECTED_PLUGIN_DIR}" ]]; then
  XCODE_APP="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1 || true)"
fi
PLUGIN_FLAGS=()
if [[ -n "$XCODE_APP" ]]; then
  PLUGIN_DIR="$XCODE_APP/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
  if [[ -d "$PLUGIN_DIR" ]]; then
    PLUGIN_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$PLUGIN_DIR")
  fi
fi

$SWIFT build $BUILD_FLAGS "${PLUGIN_FLAGS[@]}" -c "$CONFIG" --product Knot
BIN_DIR="$($SWIFT build $BUILD_FLAGS "${PLUGIN_FLAGS[@]}" -c "$CONFIG" --show-bin-path)"
APP="$PWD/build/Knot.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Knot" "$APP/Contents/MacOS/Knot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/en.lproj Resources/zh-Hans.lproj "$APP/Contents/Resources/"

# Ad-hoc signature keeps the bundle launchable for local development.
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "Built $APP"
