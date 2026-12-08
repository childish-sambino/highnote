#!/bin/bash
# Rebuilds Resources/AppIcon.icns from Resources/AppIcon.svg. Needs rsvg-convert (brew install librsvg).
# The .icns is committed, so building the app doesn't need this.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
SET="$WORK_DIR/AppIcon.iconset"
mkdir -p "$SET"

for size in 16 32 128 256 512; do
    double=$((size * 2))
    rsvg-convert -w "$size" -h "$size" Resources/AppIcon.svg -o "$SET/icon_${size}x${size}.png"
    rsvg-convert -w "$double" -h "$double" Resources/AppIcon.svg -o "$SET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
