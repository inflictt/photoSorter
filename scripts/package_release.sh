#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="${1:-1.0.0}"
# Strip leading 'v' for Info.plist CFBundleShortVersionString if present
PLIST_VERSION="${VERSION#v}"
APP_NAME="PhotoSorter"
APP_DIR="$ROOT/build/${APP_NAME}.app"
DIST_DIR="$ROOT/dist"
STAGING_DIR="$ROOT/build/dmg-staging"

echo "==> Building ${APP_NAME} v${PLIST_VERSION}..."
APP_VERSION="$PLIST_VERSION" "$ROOT/scripts/bundle.sh"

# Ad-hoc code sign so Apple Silicon macOS launches cleanly after download
echo "==> Ad-hoc signing ${APP_NAME}.app..."
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

rm -rf "$DIST_DIR" "$STAGING_DIR"
mkdir -p "$DIST_DIR" "$STAGING_DIR"

ZIP_PATH="$DIST_DIR/${APP_NAME}-${VERSION}-macOS.zip"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}-macOS.dmg"

echo "==> Creating ZIP archive: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

echo "==> Creating DMG image: $DMG_PATH"
cp -R "$APP_DIR" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
rm -rf "$STAGING_DIR"

echo "==> Generating SHA256 checksums..."
(cd "$DIST_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > SHA256SUMS.txt)

echo ""
echo "Release artifacts ready in: $DIST_DIR"
ls -lh "$DIST_DIR"
