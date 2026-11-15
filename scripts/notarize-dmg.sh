#!/bin/bash
set -euo pipefail

# Packages a Developer ID-signed Universal/arm64 DMG and submits it to Apple Notarization.
# Usage (run by the developer owning an Apple Developer Program account):
#   DEVELOPER_ID_APP="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="hiresswitcher-notary" \
#   ./scripts/notarize-dmg.sh

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/HiRes Switcher.app"
DMG_PATH="$ROOT_DIR/dist/HiRes-Switcher-1.0.0.dmg"
STAGE_DIR="$ROOT_DIR/dist/dmg-stage"

DEVELOPER_ID_APP="${DEVELOPER_ID_APP:?Set DEVELOPER_ID_APP to your 'Developer ID Application: ...' identity}"
NOTARY_PROFILE="${NOTARY_PROFILE:?Set NOTARY_PROFILE created via: xcrun notarytool store-credentials}"

"$ROOT_DIR/scripts/package-app.sh"

codesign --force --deep --options runtime --timestamp --sign "$DEVELOPER_ID_APP" "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"
cp -R "$APP_PATH" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create -volname "HiRes Switcher" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"
codesign --force --timestamp --sign "$DEVELOPER_ID_APP" "$DMG_PATH"

xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
spctl -a -t open --context context:primary-signature -v "$DMG_PATH"

echo "Notarized and stapled cleanly at: $DMG_PATH"
