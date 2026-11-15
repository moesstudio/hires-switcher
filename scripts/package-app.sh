#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="HiRes Switcher.app"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME"
BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)"

swift build --package-path "$ROOT_DIR" -c release

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_DIR/HiResSwitcher" "$APP_DIR/Contents/MacOS/HiResSwitcher"
cp "$ROOT_DIR/Sources/HiResSwitcher/Support/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Sources/HiResSwitcher/Resources/HiResSwitcher.sdef" "$APP_DIR/Contents/Resources/HiResSwitcher.sdef"
cp "$ROOT_DIR/Sources/HiResSwitcher/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Sources/HiResSwitcher/Resources/AppIconPreview.png" "$APP_DIR/Contents/Resources/AppIconPreview.png"
if [ -f "$ROOT_DIR/LICENSE" ]; then
    cp "$ROOT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
fi
if [ -d "$BIN_DIR/HiResSwitcher_HiResSwitcher.bundle" ]; then
    cp -R "$BIN_DIR/HiResSwitcher_HiResSwitcher.bundle" "$APP_DIR/Contents/Resources/"
fi

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Packaged cleanly at: $APP_DIR"
