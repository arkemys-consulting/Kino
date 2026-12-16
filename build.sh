#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
PROJECT_DIR="$PWD"
BUILD_DIR="${KINO_BUILD_DIR:-$PROJECT_DIR/.build}"
DIST_DIR="$PROJECT_DIR/Livraison"
mkdir -p "$BUILD_DIR/ModuleCache" "$DIST_DIR/Kino.app/Contents/MacOS" "$DIST_DIR/Kino.app/Contents/Resources"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
echo "enum KinoBuild { static let version = \"$VERSION\" }" > "$BUILD_DIR/BuildVersion.swift"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD_DIR/ModuleCache" \
  Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Sources/UpdaterSupport.swift Sources/UpdateNetwork.swift Sources/AppUpdate.swift Sources/KinoApp.swift -o "$DIST_DIR/Kino.app/Contents/MacOS/Kino"
mkdir -p "$DIST_DIR/Kino.app/Contents/Helpers"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD_DIR/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/BluRayWorkerMain.swift \
  -o "$DIST_DIR/Kino.app/Contents/Helpers/kino-bluray"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD_DIR/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/UpdaterSupport.swift \
  Sources/UpdaterCLI.swift "$BUILD_DIR/BuildVersion.swift" -o "$DIST_DIR/Kino.app/Contents/MacOS/maj-kino"
python3 scripts/build-bdinfo.py "$BUILD_DIR" "$DIST_DIR/Kino.app/Contents"
python3 scripts/include-mediainfo.py "$DIST_DIR/Kino.app/Contents"
xcrun swiftc -module-cache-path "$BUILD_DIR/ModuleCache" Resources/DrawIcon.swift -o "$BUILD_DIR/draw-icon"
"$BUILD_DIR/draw-icon" "$PROJECT_DIR/Resources/KinoIcon.png" "$BUILD_DIR/Kino.iconset"
/usr/bin/iconutil -c icns "$BUILD_DIR/Kino.iconset" -o "$DIST_DIR/Kino.app/Contents/Resources/Kino.icns"
cp Resources/Info.plist "$DIST_DIR/Kino.app/Contents/Info.plist"
cp VitalsUpdate.json "$DIST_DIR/Kino.app/Contents/Resources/VitalsUpdate.json"
/usr/bin/codesign --force --sign - --identifier fr.arkemys.kino.updater "$DIST_DIR/Kino.app/Contents/MacOS/maj-kino"
/usr/bin/codesign --force --sign - --identifier fr.arkemys.kino.bdinfo-rs "$DIST_DIR/Kino.app/Contents/Helpers/bdinfo-rs"
/usr/bin/codesign --force --sign - --identifier fr.arkemys.kino.bluray "$DIST_DIR/Kino.app/Contents/Helpers/kino-bluray"
/usr/bin/codesign --force --sign - --identifier fr.arkemys.kino.mediainfo "$DIST_DIR/Kino.app/Contents/Helpers/mediainfo"
/usr/bin/codesign --force --sign - "$DIST_DIR/Kino.app"
/usr/bin/codesign --verify --deep --strict "$DIST_DIR/Kino.app"
echo "Built $DIST_DIR/Kino.app (Apple Silicon only, macOS 13+)"
