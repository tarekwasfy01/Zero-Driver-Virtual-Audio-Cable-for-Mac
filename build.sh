#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${APP_BUNDLE_PATH:-$ROOT/build/Zero-Driver Virtual Audio Cable for Mac.app}"
TMP="$ROOT/build/.universal"
APP_DISPLAY_NAME="${APP_DISPLAY_NAME:-Zero-Driver Virtual Audio Cable for Mac}"
APP_BUNDLE_ID="${APP_BUNDLE_ID:-com.tarekwasfy.zerodrivervirtualaudiocable}"
ICON_SOURCE="${APP_ICON_SOURCE:-$ROOT/Assets/VirtualCables.png}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
MIN="14.2"
GO_BIN="${GO:-$(command -v go || true)}"
if [[ -z "$GO_BIN" ]]; then
  echo "Go 1.23 or later is required. Install Go or set GO=/path/to/go." >&2
  exit 2
fi

rm -rf "$OUT" "$TMP"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Helpers" "$OUT/Contents/Resources" "$TMP"
cp "$ROOT/Info.plist" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_BUNDLE_ID" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_DISPLAY_NAME" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_DISPLAY_NAME" "$OUT/Contents/Info.plist"
cp "$ICON_SOURCE" "$OUT/Contents/Resources/VirtualCables.png"
"$ROOT/tools/build-icon.sh" "$ICON_SOURCE" "$OUT/Contents/Resources/AppIcon.icns"

for ARCH in x86_64 arm64; do
  GOARCH=amd64
  [[ "$ARCH" != arm64 ]] || GOARCH=arm64
  (cd "$ROOT/backend" && GOCACHE="$TMP/gocache" CGO_ENABLED=0 GOOS=darwin GOARCH="$GOARCH" "$GO_BIN" build -trimpath -o "$TMP/CoreAudioCableServer-$ARCH" .)
  xcrun --sdk macosx clang -arch "$ARCH" -isysroot "$SDK" -mmacosx-version-min="$MIN" -fobjc-arc \
    "$ROOT/src/AudioHelpers/CableTapInput.m" -framework Foundation -framework CoreAudio -framework AudioToolbox \
    -o "$TMP/CableTapInput-$ARCH"
  xcrun --sdk macosx clang -arch "$ARCH" -isysroot "$SDK" -mmacosx-version-min="$MIN" -fobjc-arc \
    "$ROOT/src/AudioHelpers/CableSpeakerTap.m" -framework Foundation -framework CoreAudio \
    -o "$TMP/CableSpeakerTap-$ARCH"
  xcrun swiftc -parse-as-library -target "$ARCH-apple-macos$MIN" -sdk "$SDK" -module-cache-path "$TMP/modules-$ARCH" \
    "$ROOT/src/ZeroDriverAudioCableApp.swift" -o "$TMP/ZeroDriverAudioCable-$ARCH"
done

for BIN in ZeroDriverAudioCable CoreAudioCableServer CableTapInput CableSpeakerTap; do
  xcrun lipo -create "$TMP/$BIN-x86_64" "$TMP/$BIN-arm64" -output "$TMP/$BIN"
done
cp "$TMP/ZeroDriverAudioCable" "$OUT/Contents/MacOS/ZeroDriverAudioCable"
for HELPER in CoreAudioCableServer CableTapInput CableSpeakerTap; do
  cp "$TMP/$HELPER" "$OUT/Contents/Helpers/$HELPER"
  chmod 755 "$OUT/Contents/Helpers/$HELPER"
  codesign --force --sign - --identifier "com.tarekwasfy.zerodrivervirtualaudiocable.$HELPER" \
    --entitlements "$ROOT/Helper.entitlements" "$OUT/Contents/Helpers/$HELPER"
done
chmod 755 "$OUT/Contents/MacOS/ZeroDriverAudioCable"
codesign --force --sign - --entitlements "$ROOT/App.entitlements" "$OUT"
codesign --verify --deep --strict "$OUT"
echo "Built: $OUT"
