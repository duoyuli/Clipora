#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Clipora"
EXECUTABLE_NAME="Clipora"
DIST_DIR="$ROOT/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
RESOURCES_DIR="$ROOT/Resources"
ICNS_PATH="$RESOURCES_DIR/AppIcon.icns"

log() { printf '==> %s\n' "$*"; }

# Reuse the packaged icon. No Swift scripts or applications run during assembly.
test -s "$ICNS_PATH"

# Release build (SwiftPM, arm64 host)
log "Building Clipora (release)"
swift build -c release --product "$EXECUTABLE_NAME"

BIN_DIR="$(swift build -c release --show-bin-path | tail -n 1)"
BIN_PATH="$BIN_DIR/$EXECUTABLE_NAME"
if [ ! -x "$BIN_PATH" ]; then
    echo "error: built binary not found at $BIN_PATH" >&2
    exit 1
fi

ARCHS="$(lipo -archs "$BIN_PATH")"
if [ "$ARCHS" != "arm64" ]; then
    echo "error: expected arm64-only binary, got: $ARCHS" >&2
    exit 1
fi

# Assemble the .app bundle (fresh copy, then sign)
log "Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE_NAME"
cp "$RESOURCES_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"
# Only a release updates itself (release-mac.sh). A local build must not replace itself with one.
if [ -n "${CLIPORA_UPDATE_URL:-}" ]; then
    plutil -insert CliporaUpdateURL -string "$CLIPORA_UPDATE_URL" "$APP_BUNDLE/Contents/Info.plist"
fi

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null

bash "$ROOT/scripts/sign.sh" "$APP_BUNDLE"
codesign --verify --strict --deep "$APP_BUNDLE"
log "Build complete: $APP_BUNDLE"
