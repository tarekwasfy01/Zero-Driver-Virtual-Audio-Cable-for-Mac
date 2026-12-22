#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Zero-Driver Virtual Audio Cable for Mac.app"
ZIP="$ROOT/build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.zip"
KEYCHAIN="${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
APP_IDENTITY="${DEVELOPER_ID_APPLICATION_IDENTITY:-21457A9FD64B7BEBCB5DE372946571F3C6BB6851}"
NOTARY_KEY="${NOTARY_API_KEY_PATH:?Set NOTARY_API_KEY_PATH to your local App Store Connect API key file}"
NOTARY_KEY_ID="${NOTARY_API_KEY_ID:?Set NOTARY_API_KEY_ID in your local environment}"
NOTARY_ISSUER="${NOTARY_ISSUER_ID:?Set NOTARY_ISSUER_ID in your local environment}"

[[ -d "$APP" ]] || { echo "Missing built app: $APP" >&2; exit 2; }
[[ -f "$NOTARY_KEY" ]] || { echo "Missing local App Store Connect API key file." >&2; exit 2; }

for HELPER in CoreAudioCableServer CableTapInput CableSpeakerTap; do
  /usr/bin/codesign --force --sign "$APP_IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp \
    --identifier "com.tarekwasfy.zerodrivervirtualaudiocable.$HELPER" \
    --entitlements "$ROOT/Helper.entitlements" "$APP/Contents/Helpers/$HELPER"
done
/usr/bin/codesign --force --sign "$APP_IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp \
  --identifier com.tarekwasfy.zerodrivervirtualaudiocable --entitlements "$ROOT/App.entitlements" "$APP"
/usr/bin/codesign --verify --deep --strict --all-architectures --verbose=2 "$APP"

TEMP_ZIP="$ZIP.uploading"
rm -f "$ZIP" "$TEMP_ZIP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$TEMP_ZIP"
/usr/bin/xcrun notarytool submit "$TEMP_ZIP" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
  --issuer "$NOTARY_ISSUER" --wait
/usr/bin/xcrun stapler staple "$APP"
/usr/bin/xcrun stapler validate "$APP"
/usr/bin/codesign --verify --deep --strict --all-architectures --verbose=2 "$APP"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "NOTARIZED_APP=$APP"
echo "NOTARIZED_ZIP=$ZIP"
