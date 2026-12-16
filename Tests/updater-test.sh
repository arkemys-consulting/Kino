#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
UPDATER_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kino-updater-tests.XXXXXX")"
trap 'rm -rf "$UPDATER_TEST_DIR"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$UPDATER_TEST_DIR/ModuleCache" \
  Sources/Core.swift Sources/Editing.swift Sources/UpdaterSupport.swift Tests/UpdaterTests.swift -o "$UPDATER_TEST_DIR/updater-tests"
"$UPDATER_TEST_DIR/updater-tests" "$UPDATER_TEST_DIR/cases" "$PWD/Livraison/Kino.app"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$UPDATER_TEST_DIR/ModuleCache" \
  Sources/Core.swift Sources/Editing.swift Sources/UpdaterSupport.swift Sources/UpdateNetwork.swift Sources/AppUpdate.swift Tests/AppUpdateTests.swift -o "$UPDATER_TEST_DIR/app-update-tests"
"$UPDATER_TEST_DIR/app-update-tests"
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_versioning.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_release_notes.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_vitals_transport.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/test_publication_cache.py
