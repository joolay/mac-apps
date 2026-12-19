#!/bin/bash
# Builds "JoolzJamz Sync.app" (universal: Apple Silicon + Intel). Needs Xcode or the Command Line Tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
swift build -c release --arch arm64 --arch x86_64
APP="JoolzJamz Sync.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/apple/Products/Release/JoolzJamzSync "$APP/Contents/MacOS/JoolzJamzSync"
# App icon: icon/icon-1024.png -> AppIcon.icns (sips + iconutil are part of macOS)
ICONSET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz icon/icon-1024.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sips -z $((sz*2)) $((sz*2)) icon/icon-1024.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>JoolzJamz Sync</string>
<key>CFBundleDisplayName</key><string>JoolzJamz Sync</string>
<key>CFBundleIdentifier</key><string>za.co.joolay.joolzjamzsync</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>JoolzJamzSync</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-1.0.0}</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>JoolzJamz Sync copies your playlists onto the SD card you choose.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PL
codesign --force --deep --sign - "$APP"
echo "Built: $PWD/$APP  (first launch: right-click > Open)"
