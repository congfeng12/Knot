#!/usr/bin/env bash
# Builds the SwiftPM executable and assembles a runnable Knot.app bundle.
#
# Local development defaults to an ad-hoc signature. Release builds must pass
# SIGN_IDENTITY and APPLE_TEAM_ID (see scripts/sign-and-notarize.sh).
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

SIGN_IDENTITY="${SIGN_IDENTITY:-}"
SIGNING_KEYCHAIN="${SIGNING_KEYCHAIN:-}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
ENTITLEMENTS="${ENTITLEMENTS:-$PWD/Resources/Knot.entitlements}"

$SWIFT build $BUILD_FLAGS "${PLUGIN_FLAGS[@]}" -c "$CONFIG" --product Knot
BIN_DIR="$($SWIFT build $BUILD_FLAGS "${PLUGIN_FLAGS[@]}" -c "$CONFIG" --show-bin-path)"
APP="$PWD/build/Knot.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Knot" "$APP/Contents/MacOS/Knot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/en.lproj Resources/zh-Hans.lproj "$APP/Contents/Resources/"

/usr/libexec/PlistBuddy -c "Delete :KnotTeamIdentifier" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true

if [[ -n "$SIGN_IDENTITY" ]]; then
  if [[ -z "$APPLE_TEAM_ID" ]]; then
    echo "error: SIGN_IDENTITY requires APPLE_TEAM_ID for release signing" >&2
    exit 1
  fi
  if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "error: APPLE_TEAM_ID must be a 10-character uppercase alphanumeric Team ID" >&2
    exit 1
  fi
  if [[ ! -f "$ENTITLEMENTS" ]]; then
    echo "error: entitlements file not found: $ENTITLEMENTS" >&2
    exit 1
  fi

  /usr/libexec/PlistBuddy -c "Add :KnotTeamIdentifier string $APPLE_TEAM_ID" "$APP/Contents/Info.plist"

  IDENTITY_QUERY_ARGS=()
  if [[ -n "$SIGNING_KEYCHAIN" ]]; then
    IDENTITY_QUERY_ARGS+=("$SIGNING_KEYCHAIN")
  fi
  IDENTITIES="$(security find-identity -v -p codesigning "${IDENTITY_QUERY_ARGS[@]}" 2>/dev/null || true)"
  if ! printf '%s\n' "$IDENTITIES" | grep -F "$SIGN_IDENTITY" >/dev/null; then
    echo "error: signing identity not found in keychain: $SIGN_IDENTITY" >&2
    exit 1
  fi

  SIGN_ARGS=(--force --timestamp --options runtime --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS")
  if [[ -n "$SIGNING_KEYCHAIN" ]]; then
    SIGN_ARGS+=(--keychain "$SIGNING_KEYCHAIN")
  fi
  codesign "${SIGN_ARGS[@]}" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"

  INFO="$(codesign -dv --verbose=4 "$APP" 2>&1)"
  if ! printf '%s\n' "$INFO" | grep -q "^TeamIdentifier=$APPLE_TEAM_ID$"; then
    echo "error: signed app TeamIdentifier does not match APPLE_TEAM_ID" >&2
    exit 1
  fi
  if ! printf '%s\n' "$INFO" | grep -q "^Authority=Developer ID Application"; then
    echo "error: signed app is not signed with a Developer ID Application certificate" >&2
    exit 1
  fi
  if ! printf '%s\n' "$INFO" | grep -q "(runtime)"; then
    echo "error: signed app does not have Hardened Runtime enabled" >&2
    exit 1
  fi
  if ! printf '%s\n' "$INFO" | grep -q "^Timestamp="; then
    echo "error: signed app is missing a secure timestamp" >&2
    exit 1
  fi
  INJECTED_TEAM="$(/usr/libexec/PlistBuddy -c "Print :KnotTeamIdentifier" "$APP/Contents/Info.plist")"
  if [[ "$INJECTED_TEAM" != "$APPLE_TEAM_ID" ]]; then
    echo "error: Info.plist KnotTeamIdentifier does not match APPLE_TEAM_ID" >&2
    exit 1
  fi

  # Verify the leaf signing certificate's subject OU equals the declared Team ID.
  CERT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/knot-cert.XXXXXX")"
  cleanup_cert_dir() {
    rm -rf "$CERT_DIR"
  }
  trap cleanup_cert_dir EXIT
  codesign -d --extract-certificates "$CERT_DIR/cert-" "$APP" >/dev/null 2>&1 || true
  if [[ ! -f "$CERT_DIR/cert-0" ]]; then
    echo "error: could not extract the signing certificate to verify Team ID" >&2
    exit 1
  fi
  CERT_OU="$(/usr/bin/openssl x509 -inform DER -in "$CERT_DIR/cert-0" -noout -subject 2>/dev/null | /usr/bin/python3 -I -c 'import re, sys
text = sys.stdin.read()
match = re.search(r"OU\s*=\s*([^,/\n]+)", text)
print(match.group(1).strip() if match else "")' || true)"
  if [[ "$CERT_OU" != "$APPLE_TEAM_ID" ]]; then
    echo "error: signing certificate subject OU does not match APPLE_TEAM_ID" >&2
    exit 1
  fi
  cleanup_cert_dir
  trap - EXIT

  echo "Signed $APP with Developer ID Application, Hardened Runtime and timestamp (Team ID: $APPLE_TEAM_ID)"
else
  # Ad-hoc signature keeps the bundle launchable for local development. A
  # failure is reported instead of silently producing an unlaunchable bundle.
  if ! codesign --force --sign - "$APP"; then
    echo "error: ad-hoc codesign failed" >&2
    exit 1
  fi
  echo "Ad-hoc signed $APP (local development only; no Developer ID credentials)"
fi

echo "Built $APP (CONFIG=$CONFIG)"
