#!/bin/bash
# Builds Highnote from this checkout into .build/Highnote.app and signs it.
#
# macOS keys the microphone and system audio recording grants to the bundle ID plus the signing
# certificate. An Apple Development identity stays the same across rebuilds, so the grants survive
# them. Ad-hoc signing changes with every build, so macOS asks again each time.
#
# Set HIGHNOTE_SIGN_IDENTITY to pick an identity other than the first Apple Development one.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
PKG_DIR="$(pwd)"
APP="$PKG_DIR/.build/Highnote.app"

swift build -c release --product Highnote
BIN="$(swift build -c release --show-bin-path)/Highnote"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/Highnote.app/Contents/MacOS" "$STAGE_DIR/Highnote.app/Contents/Resources"
cp "$BIN" "$STAGE_DIR/Highnote.app/Contents/MacOS/Highnote"
cp "$PKG_DIR/Info.plist" "$STAGE_DIR/Highnote.app/Contents/Info.plist"
cp "$PKG_DIR/Resources/AppIcon.icns" "$STAGE_DIR/Highnote.app/Contents/Resources/AppIcon.icns"

IDENTITY="${HIGHNOTE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development/ {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
    echo "No Apple Development signing identity found. Signing ad hoc, so macOS will ask for microphone and audio recording access again after each build." >&2
    IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "$STAGE_DIR/Highnote.app"

# A running copy would keep the old binary.
pkill -f "$APP/Contents/MacOS/Highnote" || true

rm -rf "$APP"
mv "$STAGE_DIR/Highnote.app" "$APP"
echo "Built $APP. Start it with: open \"$APP\""
