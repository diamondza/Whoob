#!/usr/bin/env bash
# Build WhoopMac.app — a real macOS .app bundle (Info.plist + NSBluetoothAlwaysUsageDescription, ad-hoc
# signed) so macOS attributes Bluetooth TCC + can present the pairing prompt (a bare swift-run CLI can't).
# Runs ON the Mac:  ssh mac 'bash ~/whoop-app/build_app.sh'
set -e
cd ~/whoop-app/WhoopCore
swift build -c release --product WhoopMacCollector
APP=~/whoop-app/WhoopMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/WhoopMacCollector "$APP/Contents/MacOS/WhoopMac"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>WhoopMac</string>
  <key>CFBundleIdentifier</key><string>com.tata.whoopmac</string>
  <key>CFBundleName</key><string>WhoopMac</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>WhoopMac reads your WHOOP strap over Bluetooth.</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "built $APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Signature" || true
