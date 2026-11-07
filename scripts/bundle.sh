#!/bin/sh
# Builds Bowline and wraps the executable in a minimal, ad-hoc signed .app bundle.
# Usage: scripts/bundle.sh [debug|release]   → build/Bowline.app
set -eu
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

# Version = latest vX.Y.Z tag, build = commit count. About Bowline shows "Version 0.3.0 (157)".
TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || echo v0.0.0)"
VERSION="${TAG#v}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 0)"

APP="build/Bowline.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Bowline" "$APP/Contents/MacOS/Bowline"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for bundle in "$BIN_DIR"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>app.bowline.Bowline</string>
  <key>CFBundleName</key><string>Bowline</string>
  <key>CFBundleDisplayName</key><string>Bowline</string>
  <key>CFBundleExecutable</key><string>Bowline</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep -s - "$APP"
echo "Built $APP $VERSION ($BUILD)"
