#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kino-tests.XXXXXX")"
cleanup() { rm -rf "$TEST_ROOT"; }
trap cleanup EXIT
python3 Tests/fixtures.py "$TEST_ROOT/Fixtures"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/DependencyInstallerTests.swift -o "$TEST_ROOT/dependency-tests"
"$TEST_ROOT/dependency-tests" "$TEST_ROOT/dependencies" "$PWD/Tests/homebrew-standin.py"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/BDInfoTests.swift -o "$TEST_ROOT/bdinfo-tests"
BDINFO_ARGS=()
if [ -x Livraison/Kino.app/Contents/Helpers/bdinfo-rs ]; then
  mkdir "$TEST_ROOT/BDInfoFixtures"
  cp -R "$TEST_ROOT/Fixtures/Test Disc" "$TEST_ROOT/BDInfoFixtures/"
  python3 Tests/bdinfo-fixture.py "$TEST_ROOT/BDInfoFixtures"
  hdiutil makehybrid -iso -udf -udf-volume-name KINO_BDINFO -o "$TEST_ROOT/BDInfo.iso" "$TEST_ROOT/BDInfoFixtures/Test Disc"
  BDINFO_ARGS=("$PWD/Livraison/Kino.app/Contents/Helpers/bdinfo-rs" "$TEST_ROOT/BDInfoFixtures/Test Disc" "$TEST_ROOT/BDInfo.iso")
fi
"$TEST_ROOT/bdinfo-tests" "$TEST_ROOT/bdinfo" "$PWD/Tests/bdinfo-standin.py" "${BDINFO_ARGS[@]}"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Tests/OutputFilesTests.swift -o "$TEST_ROOT/output-files-tests"
"$TEST_ROOT/output-files-tests" "$TEST_ROOT/publication" "$TEST_ROOT/Fixtures/Track Test.mkv"
hdiutil makehybrid -iso -udf -udf-volume-name KINO_TEST_DISC -o "$TEST_ROOT/Test.iso" "$TEST_ROOT/Fixtures/Test Disc"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Tests/CoreTests.swift -o "$TEST_ROOT/core-tests"
"$TEST_ROOT/core-tests" "$TEST_ROOT/Fixtures" "$TEST_ROOT/Test.iso"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/LibraryTests.swift -o "$TEST_ROOT/library-tests"
"$TEST_ROOT/library-tests" "$TEST_ROOT/Fixtures" "$TEST_ROOT/Test.iso"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Tests/PreviewTests.swift -o "$TEST_ROOT/preview-tests"
"$TEST_ROOT/preview-tests" "$TEST_ROOT/Fixtures"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/WorkflowTests.swift -o "$TEST_ROOT/workflow-tests"
"$TEST_ROOT/workflow-tests" "$TEST_ROOT/Fixtures" "$TEST_ROOT/Test.iso"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/EditingTests.swift -o "$TEST_ROOT/editing-tests"
"$TEST_ROOT/editing-tests" "$TEST_ROOT/Fixtures"
xcrun swiftc -swift-version 5 -parse-as-library -O -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Tests/ISOTests.swift -o "$TEST_ROOT/iso-tests"
"$TEST_ROOT/iso-tests" "$TEST_ROOT/Fixtures"

xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/MakeMKVTests.swift -o "$TEST_ROOT/makemkv-tests"
"$TEST_ROOT/makemkv-tests" "$TEST_ROOT/Fixtures" "$TEST_ROOT/Test.iso" "$PWD/Tests/makemkv-standin.py"

# Synthetic public LibMMBD ABI and complete-disc robot backup checks.
xcrun clang -dynamiclib -target arm64-apple-macosx13.0 Tests/libmmbd-standin.c -o "$TEST_ROOT/libmmbd-test.dylib"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/BluRayWorkerMain.swift -o "$TEST_ROOT/kino-bluray"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/BluRayBackupTests.swift -o "$TEST_ROOT/backup-tests"
"$TEST_ROOT/backup-tests" "$TEST_ROOT/backup-cases" "$TEST_ROOT/Fixtures/Test Disc" "$TEST_ROOT/kino-bluray" "$TEST_ROOT/libmmbd-test.dylib" "$PWD/Tests/makemkv-standin.py"

xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$TEST_ROOT/ModuleCache" Sources/Core.swift Sources/Editing.swift Sources/Workflow.swift Sources/ISO.swift Sources/MakeMKV.swift Sources/BluRayBackup.swift Sources/MediaInfo.swift Sources/BDInfo.swift Sources/DependencyInstaller.swift Sources/Library.swift Tests/MediaInfoTests.swift -o "$TEST_ROOT/mediainfo-tests"
"$TEST_ROOT/mediainfo-tests" "$TEST_ROOT/mediainfo-cases" "$TEST_ROOT/Fixtures" "$PWD/Livraison/Kino.app/Contents/Helpers/mediainfo" "$PWD/Tests/mediainfo-standin.py"
