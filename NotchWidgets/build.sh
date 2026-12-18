#!/bin/zsh
# Compila NotchWidgets y crea build/NotchWidgets.app (solo necesita las Command Line Tools).
set -e
cd "$(dirname "$0")"

APP=build/NotchWidgets.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -parse-as-library -swift-version 5 \
  -target "$(uname -m)-apple-macos14.0" \
  Sources/*.swift \
  -o "$APP/Contents/MacOS/NotchWidgets"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>NotchWidgets</string>
  <key>CFBundleDisplayName</key><string>NotchWidgets</string>
  <key>CFBundleIdentifier</key><string>local.notchwidgets</string>
  <key>CFBundleExecutable</key><string>NotchWidgets</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>NotchWidgets muestra la canción que suena en Música y te deja pausarla o cambiarla desde el notch.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Listo: $APP"
