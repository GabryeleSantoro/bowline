#!/bin/sh
# Renders assets/logo.svg → assets/AppIcon.icns (committed, so bundling needs no extra tools).
# Needs rsvg-convert: brew install librsvg
set -eu
cd "$(dirname "$0")/.."

SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  rsvg-convert -w "$s" assets/logo.svg -o "$SET/icon_${s}x${s}.png"
  rsvg-convert -w "$((s * 2))" assets/logo.svg -o "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o assets/AppIcon.icns
echo "Wrote assets/AppIcon.icns"
