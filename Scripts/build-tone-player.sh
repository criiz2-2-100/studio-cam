#!/bin/bash
# Builds a tiny tone source app for testing Studio Cam's real system-audio capture
# without playing Logic Pro. The app is written to /tmp/studio-cam-research/TonePlayer.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="/tmp/studio-cam-research"
APP="$TMP/TonePlayer.app"
ARCH="$(uname -m)"

mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.studiocam.toneplayer</string>
  <key>CFBundleName</key><string>TonePlayer</string>
  <key>CFBundleDisplayName</key><string>TonePlayer</string>
  <key>CFBundleExecutable</key><string>TonePlayer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF

swiftc -O -target "${ARCH}-apple-macosx15.0" \
  "$ROOT/Scripts/tone-player.swift" \
  -framework AVFoundation -framework AppKit \
  -o "$APP/Contents/MacOS/TonePlayer"
codesign --force --sign - "$APP"
echo "Built $APP"
