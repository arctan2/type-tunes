#!/bin/bash
# Builds TypeTunes.app in ./build
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f Resources/track.mp3 ]; then
  echo "error: put your song at Resources/track.mp3 first" >&2
  exit 1
fi

# Universal binary (Apple Silicon + Intel) without needing full Xcode
swift build -c release --triple arm64-apple-macosx13.0
swift build -c release --triple x86_64-apple-macosx13.0
mkdir -p build
BIN=build/TypeTunes-universal
lipo -create -output "$BIN" \
  .build/arm64-apple-macosx/release/TypeTunes \
  .build/x86_64-apple-macosx/release/TypeTunes

APP=build/TypeTunes.app
rm -rf "$APP" build/TypeTunes.zip
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/TypeTunes"
cp Resources/track.mp3 "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>TypeTunes</string>
    <key>CFBundleDisplayName</key><string>TypeTunes</string>
    <key>CFBundleIdentifier</key><string>local.type-tunes</string>
    <key>CFBundleExecutable</key><string>TypeTunes</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

# Zip for distribution (ditto keeps the bundle structure + signature intact)
ditto -c -k --keepParent "$APP" build/TypeTunes.zip
echo "Zipped build/TypeTunes.zip"
