#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
PLAYLIST_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kino-playlist-tests.XXXXXX")"
trap 'rm -rf "$PLAYLIST_TEST_DIR"' EXIT
python3 Tests/fixtures.py "$PLAYLIST_TEST_DIR/Fixtures"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$PLAYLIST_TEST_DIR/ModuleCache" Sources/Core.swift Sources/Editing.swift Tests/PlaylistTests.swift -o "$PLAYLIST_TEST_DIR/playlist-tests"
"$PLAYLIST_TEST_DIR/playlist-tests" "$PLAYLIST_TEST_DIR/Fixtures"
