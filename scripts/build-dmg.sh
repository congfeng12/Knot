#!/usr/bin/env bash
# Build a styled drag-to-install DMG for a macOS .app bundle.
#
# Usage:
#   scripts/build-dmg.sh <App.app> <Output.dmg>
#
# Environment overrides:
#   DMG_BACKGROUND, DMG_VOLUME_NAME, DMG_WINDOW_WIDTH/HEIGHT, DMG_ICON_SIZE,
#   DMG_APP_X/Y, DMG_APPS_X/Y, DMG_WINDOW_X/Y
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: $0 <App.app> <Output.dmg>" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="$1"
OUTPUT_PATH="$2"
APP_NAME="$(basename "$APP_PATH" .app)"
VOLUME_NAME="${DMG_VOLUME_NAME:-$APP_NAME}"
if [[ -n "${DMG_BACKGROUND:-}" ]]; then
  BACKGROUND="$DMG_BACKGROUND"
elif [[ -f "$PWD/scripts/dmg-background.png" ]]; then
  BACKGROUND="$PWD/scripts/dmg-background.png"
else
  BACKGROUND="$SCRIPT_DIR/dmg-background.png"
fi
WINDOW_WIDTH="${DMG_WINDOW_WIDTH:-640}"
WINDOW_HEIGHT="${DMG_WINDOW_HEIGHT:-420}"
WINDOW_X="${DMG_WINDOW_X:-140}"
WINDOW_Y="${DMG_WINDOW_Y:-140}"
ICON_SIZE="${DMG_ICON_SIZE:-100}"
APP_X="${DMG_APP_X:-170}"
APP_Y="${DMG_APP_Y:-205}"
APPS_X="${DMG_APPS_X:-470}"
APPS_Y="${DMG_APPS_Y:-205}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: app bundle not found: $APP_PATH" >&2
  exit 1
fi
if [[ ! -f "$BACKGROUND" ]]; then
  echo "error: DMG background not found: $BACKGROUND" >&2
  exit 1
fi
if [[ -d "/Volumes/$VOLUME_NAME" ]]; then
  echo "error: a volume named '$VOLUME_NAME' is already mounted; eject it or set DMG_VOLUME_NAME to a unique name" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUTPUT_PATH")"
OUTPUT_DIR="$(cd "$(dirname "$OUTPUT_PATH")" && pwd)"
OUTPUT_PATH="$OUTPUT_DIR/$(basename "$OUTPUT_PATH")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-dmg.XXXXXX")"
STAGE="$WORK/stage"
MOUNT="/Volumes/$VOLUME_NAME"
TEMP_DMG="$WORK/${APP_NAME}-rw.dmg"
MOUNTED=0

cleanup() {
  if [[ "$MOUNTED" == "1" ]]; then
    hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$STAGE/.background"
# Preserve signature/notarization tickets and bundle metadata when staging.
ditto "$APP_PATH" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp "$BACKGROUND" "$STAGE/.background/background.png"
find "$STAGE" -name '.DS_Store' -delete 2>/dev/null || true

echo "Creating writable DMG..."
hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$TEMP_DMG" >/dev/null

echo "Mounting DMG for Finder layout..."
hdiutil attach -readwrite -noverify -noautoopen "$TEMP_DMG" >/dev/null
MOUNTED=1
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [[ -d "$MOUNT" ]] && break
  sleep 0.5
done
if [[ ! -d "$MOUNT" ]]; then
  echo "error: mounted volume not found at $MOUNT" >&2
  exit 1
fi

# Custom volume icon (and keep the hidden background folder invisible).
if [[ -f "$APP_PATH/Contents/Resources/AppIcon.icns" ]]; then
  cp "$APP_PATH/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
  /usr/bin/SetFile -a C "$MOUNT" 2>/dev/null || true
fi
/usr/bin/SetFile -a V "$MOUNT/.background" 2>/dev/null || true
/usr/bin/SetFile -a V "$MOUNT/.VolumeIcon.icns" 2>/dev/null || true

layout_ok=0
for attempt in 1 2 3; do
  if osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLUME_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {$WINDOW_X, $WINDOW_Y, $((WINDOW_X + WINDOW_WIDTH)), $((WINDOW_Y + WINDOW_HEIGHT))}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to $ICON_SIZE
    set text size of viewOptions to 13
    set label position of viewOptions to bottom
    set background picture of viewOptions to (POSIX file "$MOUNT/.background/background.png") as alias
    set the bounds of container window to {$WINDOW_X, $WINDOW_Y, $((WINDOW_X + WINDOW_WIDTH)), $((WINDOW_Y + WINDOW_HEIGHT))}
    set position of item "$APP_NAME.app" of container window to {$APP_X, $APP_Y}
    set position of item "Applications" of container window to {$APPS_X, $APPS_Y}
    update without registering applications
    delay 1
    set the bounds of container window to {$WINDOW_X, $WINDOW_Y, $((WINDOW_X + WINDOW_WIDTH)), $((WINDOW_Y + WINDOW_HEIGHT))}
    close
  end tell
end tell
APPLESCRIPT
  then
    layout_ok=1
    break
  fi
  echo "warning: Finder layout attempt $attempt failed; retrying..." >&2
  sleep 1
done

if [[ "$layout_ok" != "1" ]]; then
  echo "warning: Finder layout failed; keeping Applications shortcut without custom window layout" >&2
fi

# Give Finder time to flush .DS_Store before detaching.
sync
sleep 1
if ! hdiutil detach "$MOUNT" -quiet; then
  sleep 2
  hdiutil detach "$MOUNT" -force -quiet
fi
MOUNTED=0

rm -f "$OUTPUT_PATH"
echo "Compressing DMG..."
hdiutil convert "$TEMP_DMG" -quiet -format UDZO -imagekey zlib-level=9 -o "$OUTPUT_PATH" >/dev/null
hdiutil verify "$OUTPUT_PATH" >/dev/null
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  DMG_SIGN_ARGS=(--force --timestamp --sign "$SIGN_IDENTITY")
  if [[ -n "${SIGNING_KEYCHAIN:-}" ]]; then
    DMG_SIGN_ARGS+=(--keychain "$SIGNING_KEYCHAIN")
  fi
  codesign "${DMG_SIGN_ARGS[@]}" "$OUTPUT_PATH"
  codesign --verify --strict --verbose=2 "$OUTPUT_PATH"
  echo "Signed $OUTPUT_PATH"
fi
echo "Built $OUTPUT_PATH"
