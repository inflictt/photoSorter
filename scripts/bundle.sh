#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "Building PhotoSorter (release)..."
# On macOS 27 Command Line Tools, SwiftUIMacros plugin is omitted; use MacOSX26.5.sdk when available.
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ] && [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    echo "Using SDKROOT=$SDKROOT (avoids missing SwiftUIMacros in CLT 27.2)"
fi
swift build -c release

BIN="$ROOT/.build/release/PhotoSorter"
APP="$ROOT/build/PhotoSorter.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
APP_VERSION="${APP_VERSION:-1.0.0}"

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

cp "$BIN" "$MACOS/PhotoSorter"
chmod +x "$MACOS/PhotoSorter"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>PhotoSorter</string>
    <key>CFBundleDisplayName</key>
    <string>PhotoSorter</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.PhotoSorter</string>
    <key>CFBundleVersion</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>PhotoSorter</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSRequiresAquaSystemAppearance</key>
    <false/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>PhotoSorter runs a local Wi-Fi server so you can cast photos live to your TV browser or Chromecast on the same network.</string>
</dict>
</plist>
EOF

echo "Bundled app at: $APP"
echo "Run with: open \"$APP\""
