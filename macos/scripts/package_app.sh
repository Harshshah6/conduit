#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BINARY_PATH="$MACOS_DIR/.build/apple/Products/Release/ConduitApp"
APP_DIR="$MACOS_DIR/.build/Conduit.app"

if [[ ! -x "$BINARY_PATH" ]]; then
  echo "Universal binary not found at $BINARY_PATH. Building release first..."
  (cd "$MACOS_DIR" && swift build -c release --arch x86_64 --arch arm64)
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BINARY_PATH" "$APP_DIR/Contents/MacOS/ConduitApp"
if [[ -f "$MACOS_DIR/Resources/AppIcon.icns" ]]; then
  cp "$MACOS_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ConduitApp</string>
    <key>CFBundleIdentifier</key>
    <string>local.conduit.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Conduit</string>
    <key>CFBundleDisplayName</key>
    <string>Conduit</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>0.5.1</string>
    <key>CFBundleVersion</key>
    <string>6</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSUserNotificationAlertStyle</key>
    <string>banner</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Conduit discovers and communicates directly with your paired Android devices over your local Wi-Fi network.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_conduit._tcp</string>
    </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
echo "Packaged: $APP_DIR"
