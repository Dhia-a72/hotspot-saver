#!/bin/bash
# Builds "build/Hotspot Saver.app". Needs only Apple's Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Hotspot Saver.app"
STAGE="build/stage.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/*.swift -o "$STAGE/Contents/MacOS/HotspotSaver"
cat > "$STAGE/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.hotspotsaver</string>
<key>CFBundleName</key><string>Hotspot Saver</string>
<key>CFBundleExecutable</key><string>HotspotSaver</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$STAGE" 2>/dev/null
rm -rf "$APP"
mv "$STAGE" "$APP"
echo "Built $APP"
