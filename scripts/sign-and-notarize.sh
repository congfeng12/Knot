#!/usr/bin/env bash
# Release signing, Apple notarization, stapling and packaging for Knot.
#
# Usage (CI):
#   VERSION=1.0.0 bash scripts/sign-and-notarize.sh
#
# Required environment (GitHub Actions secrets; never commit values):
#   APPLE_TEAM_ID
#   SIGN_IDENTITY or DEVELOPER_ID_APPLICATION_IDENTITY
#   DEVELOPER_ID_APPLICATION_P12_BASE64
#   DEVELOPER_ID_APPLICATION_P12_PASSWORD
#   APPSTORE_CONNECT_API_KEY_ID / APPSTORE_CONNECT_API_ISSUER_ID /
#     APPSTORE_CONNECT_API_PRIVATE_KEY_BASE64
#   or Apple ID fallback: NOTARY_APPLE_ID / NOTARY_APP_SPECIFIC_PASSWORD
#
# Optional:
#   VERSION (release tag without leading "v"; also derived from GITHUB_REF_NAME)
#
# This script runs the complete order fail-closed:
#   build Release app -> sign app -> notarize app -> staple app ->
#   build/sign DMG -> notarize DMG -> staple DMG -> zip + SHA256SUMS.
set -euo pipefail
umask 077

cd "$(dirname "$0")/.."

VERSION="${VERSION:-${GITHUB_REF_NAME:-}}"
VERSION="${VERSION#v}"
if [[ -z "$VERSION" ]]; then
  echo "::error title=Release version missing::VERSION or GITHUB_REF_NAME is required" >&2
  exit 1
fi

SIGN_IDENTITY="${SIGN_IDENTITY:-${DEVELOPER_ID_APPLICATION_IDENTITY:-}}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
P12_BASE64="${DEVELOPER_ID_APPLICATION_P12_BASE64:-}"
P12_PASSWORD="${DEVELOPER_ID_APPLICATION_P12_PASSWORD:-}"
API_KEY_ID="${APPSTORE_CONNECT_API_KEY_ID:-}"
API_ISSUER_ID="${APPSTORE_CONNECT_API_ISSUER_ID:-}"
API_PRIVATE_KEY_BASE64="${APPSTORE_CONNECT_API_PRIVATE_KEY_BASE64:-}"
APPLE_ID="${NOTARY_APPLE_ID:-}"
APPLE_APP_PASSWORD="${NOTARY_APP_SPECIFIC_PASSWORD:-}"

missing=()
[[ -n "$SIGN_IDENTITY" ]] || missing+=("SIGN_IDENTITY/DEVELOPER_ID_APPLICATION_IDENTITY")
[[ -n "$APPLE_TEAM_ID" ]] || missing+=("APPLE_TEAM_ID")
[[ -n "$P12_BASE64" ]] || missing+=("DEVELOPER_ID_APPLICATION_P12_BASE64")
[[ -n "$P12_PASSWORD" ]] || missing+=("DEVELOPER_ID_APPLICATION_P12_PASSWORD")

use_api_key=0
if [[ -n "$API_KEY_ID" && -n "$API_ISSUER_ID" && -n "$API_PRIVATE_KEY_BASE64" ]]; then
  use_api_key=1
elif [[ -n "$APPLE_ID" && -n "$APPLE_APP_PASSWORD" ]]; then
  use_api_key=0
else
  missing+=("APPSTORE_CONNECT_API_KEY_ID+APPSTORE_CONNECT_API_ISSUER_ID+APPSTORE_CONNECT_API_PRIVATE_KEY_BASE64 (or NOTARY_APPLE_ID+NOTARY_APP_SPECIFIC_PASSWORD)")
fi

if [[ "${#missing[@]}" -gt 0 ]]; then
  echo "::error title=Missing release signing secrets::Required secrets are missing: ${missing[*]}" >&2
  exit 1
fi
if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "::error title=Invalid Team ID::APPLE_TEAM_ID must be a 10-character uppercase alphanumeric Team ID" >&2
  exit 1
fi

# Version/tag contract: v1.0.0 must exactly match CFBundleShortVersionString 1.0.0.
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)"
if [[ "$PLIST_VERSION" != "$VERSION" ]]; then
  echo "::error title=Version mismatch::Release tag version '$VERSION' does not match Info.plist CFBundleShortVersionString '$PLIST_VERSION'" >&2
  exit 1
fi
echo "Release version verified: $VERSION (CONFIG=release, signed Developer ID distribution)"

WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/knot-release.XXXXXX")"
KEYCHAIN="$WORK/knot-signing.keychain-db"
KEYCHAIN_PASSWORD="$(openssl rand -base64 32)"
P12_PATH="$WORK/knot-developer-id.p12"
API_KEY_PATH="$WORK/notary-api-key.p8"
APP_ZIP="$WORK/Knot-app-notarize.zip"
CLEANUP_DONE=0

cleanup() {
  if [[ "$CLEANUP_DONE" == "1" ]]; then return; fi
  CLEANUP_DONE=1
  security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
  rm -f "$P12_PATH" "$API_KEY_PATH" "$WORK"/notary-*.json "$WORK"/notary-*.log 2>/dev/null || true
  rm -f "$APP_ZIP" 2>/dev/null || true
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

echo "Preparing temporary signing keychain..."
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
security set-keychain-settings -lut 21600 "$KEYCHAIN" >/dev/null
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null

printf '%s' "$P12_BASE64" | tr -d '\r\n' | base64 -D > "$P12_PATH"
security import "$P12_PATH" -k "$KEYCHAIN" \
  -P "$P12_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
rm -f "$P12_PATH"

# Allow headless codesign access without modifying any user keychain search list.
security set-key-partition-list -S apple-tool:,apple: \
  -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null

if ! security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -F "$SIGN_IDENTITY" >/dev/null; then
  echo "::error title=Signing identity missing::Developer ID Application identity not found in temporary keychain" >&2
  exit 1
fi

NOTARY_AUTH_ARGS=()
if [[ "$use_api_key" == "1" ]]; then
  printf '%s' "$API_PRIVATE_KEY_BASE64" | tr -d '\r\n' | base64 -D > "$API_KEY_PATH"
  chmod 600 "$API_KEY_PATH"
  NOTARY_AUTH_ARGS=(--key "$API_KEY_PATH" --key-id "$API_KEY_ID" --issuer "$API_ISSUER_ID")
else
  NOTARY_AUTH_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi

notarize() {
  local target="$1"
  local label="$2"
  local result_json="$WORK/notary-${label}.json"
  local stderr_log="$WORK/notary-${label}.log"
  local exit_code=0
  set +e
  xcrun notarytool submit "$target" "${NOTARY_AUTH_ARGS[@]}" \
    --wait --output-format json > "$result_json" 2> "$stderr_log"
  exit_code=$?
  set -e

  local status submission_id
  status="$(/usr/bin/python3 -I -c 'import json, sys
try:
    with open(sys.argv[1]) as handle:
        data = json.load(handle)
    print(data.get("status") or "")
except Exception:
    print("")' "$result_json" 2>/dev/null || true)"
  submission_id="$(/usr/bin/python3 -I -c 'import json, sys
try:
    with open(sys.argv[1]) as handle:
        data = json.load(handle)
    print(data.get("id") or data.get("submissionId") or "")
except Exception:
    print("")' "$result_json" 2>/dev/null || true)"

  if [[ "$exit_code" -ne 0 || "$status" != "Accepted" ]]; then
    echo "::error title=Notarization failed::$label was not accepted (status=${status:-unknown}, exit=$exit_code, id=${submission_id:-unknown})" >&2
    if [[ -n "$submission_id" ]]; then
      local log_json="$WORK/notary-${label}-log.json"
      set +e
      xcrun notarytool log "$submission_id" "${NOTARY_AUTH_ARGS[@]}" > "$log_json" 2>> "$stderr_log"
      local log_exit=$?
      set -e
      if [[ "$log_exit" -eq 0 && -s "$log_json" ]]; then
        /usr/bin/python3 -I -c 'import json, sys
try:
    with open(sys.argv[1]) as handle:
        data = json.load(handle)
    issues = data.get("issues") or []
    print(f"Notarization issues for {sys.argv[2]}: {len(issues)}")
    for issue in issues[:30]:
        severity = issue.get("severity", "")
        message = issue.get("message", "")
        path = issue.get("path", "")
        print(f"[{severity}] {message} {path}".rstrip())
except Exception as error:
    print(f"Could not summarize notarization log: {error}")' "$log_json" "$label" || true
      else
        echo "Could not fetch notarization log for submission $submission_id" >&2
      fi
    fi
    if [[ -s "$stderr_log" ]]; then
      echo "notarytool diagnostics:" >&2
      tail -n 30 "$stderr_log" >&2 || true
    fi
    exit 1
  fi
  echo "Notarization accepted for $label (id=${submission_id:-unknown})"
}

echo "Building signed Release app..."
CONFIG=release \
SIGN_IDENTITY="$SIGN_IDENTITY" \
SIGNING_KEYCHAIN="$KEYCHAIN" \
ENTITLEMENTS="$PWD/Resources/Knot.entitlements" \
APPLE_TEAM_ID="$APPLE_TEAM_ID" \
  bash scripts/build-app.sh release

APP="$PWD/build/Knot.app"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "Submitting app for notarization..."
ditto -c -k --keepParent "$APP" "$APP_ZIP"
notarize "$APP_ZIP" app
rm -f "$APP_ZIP"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"

DMG="$PWD/build/Knot-${VERSION}.dmg"
echo "Building signed DMG from stapled app..."
SIGN_IDENTITY="$SIGN_IDENTITY" \
SIGNING_KEYCHAIN="$KEYCHAIN" \
  bash scripts/build-dmg.sh "$APP" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

echo "Submitting DMG for notarization..."
notarize "$DMG" dmg
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
hdiutil verify "$DMG" >/dev/null
# spctl's DMG evaluation flags vary across macOS releases; log a warning only.
if ! spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" >/dev/null 2>&1; then
  echo "warning: spctl open assessment for DMG did not pass; hdiutil/stapler validation succeeded" >&2
fi

ZIP="$PWD/build/Knot-${VERSION}-macOS.zip"
echo "Packaging final zip after stapling..."
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

cd "$PWD/build"
shasum -a 256 "Knot-${VERSION}-macOS.zip" "Knot-${VERSION}.dmg" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
ls -lh "Knot-${VERSION}-macOS.zip" "Knot-${VERSION}.dmg" SHA256SUMS.txt
echo "Release artifacts ready (signed, notarized, stapled): Knot-${VERSION}-macOS.zip, Knot-${VERSION}.dmg, SHA256SUMS.txt"
