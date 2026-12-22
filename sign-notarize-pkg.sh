#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Zero-Driver Virtual Audio Cable for Mac.app"
PKG="$ROOT/build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.pkg"
KEYCHAIN="${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
APP_IDENTITY="${DEVELOPER_ID_APPLICATION_IDENTITY:-21457A9FD64B7BEBCB5DE372946571F3C6BB6851}"
INSTALLER_IDENTITY="${DEVELOPER_ID_INSTALLER_IDENTITY:-EA15B72885CF7A0484ED8F5E34D97CDD8074C27A}"
NOTARY_KEY="${NOTARY_API_KEY_PATH:-$HOME/.codex/secrets/apple/AuthKey_ADS3HXK2C8.p8}"
NOTARY_KEY_ID="${NOTARY_API_KEY_ID:-ADS3HXK2C8}"
NOTARY_ISSUER="${NOTARY_ISSUER_ID:-547b3a53-ac12-42e4-a428-ab8b308d2c08}"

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

rm -f "$PKG"
/usr/bin/pkgbuild --component "$APP" --install-location /Applications \
  --identifier com.tarekwasfy.zerodrivervirtualaudiocable.pkg --version 0.1.0 "$PKG"
/usr/bin/productsign --sign "$INSTALLER_IDENTITY" --keychain "$KEYCHAIN" "$PKG" "$PKG.signed"
mv "$PKG.signed" "$PKG"
/usr/sbin/pkgutil --check-signature "$PKG"

/usr/bin/xcrun notarytool submit "$PKG" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
  --issuer "$NOTARY_ISSUER" --wait
/usr/bin/xcrun stapler staple "$PKG"
/usr/bin/xcrun stapler validate "$PKG"
echo "NOTARIZED_PACKAGE=$PKG"
