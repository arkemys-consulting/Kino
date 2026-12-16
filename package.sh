#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
PROJECT_DIR="$PWD"
BUILD_DIR="${KINO_BUILD_DIR:-$PROJECT_DIR/.build}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
STAGE_DIR="$(mktemp -d "$BUILD_DIR/kino-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
/usr/bin/codesign --verify --strict Livraison/Kino.app
for BINARY in Livraison/Kino.app/Contents/MacOS/Kino Livraison/Kino.app/Contents/MacOS/maj-kino Livraison/Kino.app/Contents/Helpers/bdinfo-rs Livraison/Kino.app/Contents/Helpers/kino-bluray Livraison/Kino.app/Contents/Helpers/mediainfo; do
  [ "$(xcrun lipo -archs "$BINARY")" = arm64 ]
done
/usr/bin/ditto Livraison/Kino.app "$STAGE_DIR/Kino.app"
ln -s /Applications "$STAGE_DIR/Applications"
cp Resources/INSTALLER.txt "$STAGE_DIR/Installation.txt"
cp 'Resources/Installer maj-kino.command' "$STAGE_DIR/Installer maj-kino.command"
chmod +x "$STAGE_DIR/Installer maj-kino.command"
hdiutil create -volname Kino -fs APFS -srcfolder "$STAGE_DIR" -ov -format UDZO "Livraison/Kino-$VERSION-arm64.dmg"
hdiutil verify "Livraison/Kino-$VERSION-arm64.dmg"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent Livraison/Kino.app "Livraison/Kino-$VERSION-arm64.zip"
(
  cd Livraison
  shasum -a 256 "Kino-$VERSION-arm64.dmg"
) > "Livraison/Kino-$VERSION-arm64.dmg.sha256"
(
  cd Livraison
  shasum -a 256 "Kino-$VERSION-arm64.zip"
) > "Livraison/Kino-$VERSION-arm64.zip.sha256"
# Old maj-kino versions request this name. Its payload is ARM64 only.
cp "Livraison/Kino-$VERSION-arm64.zip" "Livraison/Kino-$VERSION-universal.zip"
(
  cd Livraison
  shasum -a 256 "Kino-$VERSION-universal.zip"
) > "Livraison/Kino-$VERSION-universal.zip.sha256"
