#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="HiRes Switcher.app"
DIST_DIR="$ROOT_DIR/dist"

APP_ONLY=false
TARGET_ARCH="all"

usage() {
    echo "Usage: $0 [--app-only] [arm64|x86_64|all]" >&2
    exit 1
}

for arg in "$@"; do
    case "$arg" in
        --app-only)
            APP_ONLY=true
            ;;
        arm64|x86_64|all)
            TARGET_ARCH="$arg"
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            usage
            ;;
    esac
done

case "$TARGET_ARCH" in
    all)
        ARCHS=("arm64" "x86_64")
        rm -rf "$DIST_DIR/$APP_NAME"
        ;;
    arm64|x86_64)
        ARCHS=("$TARGET_ARCH")
        ;;
esac

package_arch() {
    local ARCH="$1"
    local SCRATCH_DIR="$ROOT_DIR/.build/$ARCH"
    local ARCH_DIST_DIR="$DIST_DIR/$ARCH"
    local APP_DIR="$ARCH_DIST_DIR/$APP_NAME"

    echo "==> Building HiRes Switcher ($ARCH)..."
    swift build --package-path "$ROOT_DIR" --scratch-path "$SCRATCH_DIR" -c release --arch "$ARCH"
    local BIN_DIR
    BIN_DIR="$(swift build --package-path "$ROOT_DIR" --scratch-path "$SCRATCH_DIR" -c release --arch "$ARCH" --show-bin-path)"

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

    local ACTUAL_ARCH
    ACTUAL_ARCH="$(lipo -archs "$APP_DIR/Contents/MacOS/HiResSwitcher")"
    if [ "$ACTUAL_ARCH" != "$ARCH" ]; then
        echo "Error: expected architecture '$ARCH' for $APP_DIR, got '$ACTUAL_ARCH'" >&2
        exit 1
    fi

    codesign --force --deep --sign - "$APP_DIR"
    codesign --verify --deep --strict "$APP_DIR"
    echo "Packaged cleanly at: $APP_DIR ($ACTUAL_ARCH)"

    if [ "$APP_ONLY" = false ]; then
        local ZIP_PATH="$DIST_DIR/HiResSwitcher-macOS-${ARCH}.zip"
        local DMG_PATH="$DIST_DIR/HiResSwitcher-macOS-${ARCH}.dmg"
        local STAGE_DIR="$DIST_DIR/.dmg-stage-${ARCH}"

        rm -f "$ZIP_PATH" "$DMG_PATH"
        rm -rf "$STAGE_DIR"

        ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

        mkdir -p "$STAGE_DIR"
        cp -R "$APP_DIR" "$STAGE_DIR/"
        ln -s /Applications "$STAGE_DIR/Applications"
        hdiutil create -volname "HiRes Switcher" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"
        rm -rf "$STAGE_DIR"

        echo "Archives created: $ZIP_PATH and $DMG_PATH"
    fi
}

for ARCH in "${ARCHS[@]}"; do
    package_arch "$ARCH"
done
