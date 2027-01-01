#!/bin/bash
# Builds "JoolzArcade.app" for Intel Macs. Needs Xcode or the Command Line Tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
swift build -c release --arch x86_64
BIN="$(swift build -c release --arch x86_64 --show-bin-path)/JoolzArcade"
APP="JoolzArcade.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/JoolzArcade"
ICONSET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz icon/icon-1024.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sips -z $((sz*2)) $((sz*2)) icon/icon-1024.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
[ -f companion/companion.apk ] && cp companion/companion.apk "$APP/Contents/Resources/companion.apk"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>JoolzArcade</string>
<key>CFBundleDisplayName</key><string>JoolzArcade</string>
<key>CFBundleIdentifier</key><string>za.co.joolay.joolzarcade</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>JoolzArcade</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-0.1.0}</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRemovableVolumesUsageDescription</key><string>JoolzArcade reads and edits the games on your console's SD card.</string>
<key>NSNetworkVolumesUsageDescription</key><string>JoolzArcade can keep its library on a network drive.</string>
<key>NSLocalNetworkUsageDescription</key><string>JoolzArcade manages your console over Wi-Fi.</string>
</dict></plist>
PL
codesign --force --deep --sign - "$APP"
echo "Built: $PWD/$APP  (first launch: right-click > Open)"
