#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
KINO_RELEASE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
KINO_RELEASE_TAG="v$KINO_RELEASE_VERSION"
KINO_RELEASE_REPO="arkemys-consulting/Kino"
KINO_RELEASE_SHA="$(git rev-parse HEAD)"
KINO_RELEASE_NOTES="$(mktemp "${TMPDIR:-/tmp}/kino-release-notes.XXXXXX")"
trap 'rm -f "$KINO_RELEASE_NOTES"' EXIT
python3 scripts/release_notes.py "$KINO_RELEASE_VERSION" > "$KINO_RELEASE_NOTES"
if gh release view "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --json isDraft --jq .isDraft > /dev/null 2>&1; then
  KINO_RELEASE_DRAFT="$(gh release view "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --json isDraft --jq .isDraft)"
  if [ "$KINO_RELEASE_DRAFT" != true ]; then
    echo "$KINO_RELEASE_TAG is already published; immutable assets kept."
    exit 0
  fi
else
  gh release create "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --draft \
    --target "$KINO_RELEASE_SHA" --title "Kino $KINO_RELEASE_VERSION" --notes-file "$KINO_RELEASE_NOTES"
fi
gh release edit "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --notes-file "$KINO_RELEASE_NOTES"
gh release upload "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --clobber \
  "Livraison/Kino-$KINO_RELEASE_VERSION-arm64.dmg" \
  "Livraison/Kino-$KINO_RELEASE_VERSION-arm64.dmg.sha256" \
  "Livraison/Kino-$KINO_RELEASE_VERSION-arm64.zip" \
  "Livraison/Kino-$KINO_RELEASE_VERSION-arm64.zip.sha256" \
  "Livraison/Kino-$KINO_RELEASE_VERSION-universal.zip" \
  "Livraison/Kino-$KINO_RELEASE_VERSION-universal.zip.sha256"
gh release edit "$KINO_RELEASE_TAG" --repo "$KINO_RELEASE_REPO" --draft=false --latest
