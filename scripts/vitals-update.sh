#!/bin/bash
# Download a verified, commit-pinned release using the caller's configured SSH connection.
# The caller supplies fixed KINO_UPDATE_HOST and KINO_UPDATE_SOURCE registry values.
set -euo pipefail
fail() { echo "Kino update: $*" >&2; exit 1; }
KINO_EXPECTED_COMMIT=""
KINO_VERIFY_ONLY=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --expected-commit) [ "$#" -ge 2 ] || fail "Missing commit"; KINO_EXPECTED_COMMIT="$2"; shift 2 ;;
    --verify-only) KINO_VERIFY_ONLY=true; shift ;;
    *) fail "Unknown argument: $1" ;;
  esac
done
[[ "$KINO_EXPECTED_COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "Expected a full lowercase commit SHA"
[[ "${KINO_UPDATE_HOST:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]*$ ]] || fail "Missing or invalid configured SSH host"
[[ "${KINO_UPDATE_SOURCE:-}" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "Missing or invalid configured source folder"
KINO_UPDATE_TEMP="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/kino-vitals.XXXXXX")"
trap 'KINO_EXIT_STATUS=$?; /bin/rm -rf "$KINO_UPDATE_TEMP"; exit "$KINO_EXIT_STATUS"' EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
KINO_SSH=(/usr/bin/ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 "$KINO_UPDATE_HOST")
echo "Kino: checking the published release for ${KINO_EXPECTED_COMMIT}..."
"${KINO_SSH[@]}" "/bin/bash -s -- '$KINO_UPDATE_SOURCE' '$KINO_EXPECTED_COMMIT'" > "$KINO_UPDATE_TEMP/VerifiedRelease.json" <<'REMOTE'
set -euo pipefail
repo="$1"; expected="$2"
manifest="$(/usr/bin/git -C "$repo" show "$expected:VitalsUpdate.json")"
field() { printf '%s' "$manifest" | /usr/bin/plutil -extract "$1" raw -o - -; }
[ "$(field id)" = kino ] && [ "$(field bundleIdentifier)" = fr.arkemys.kino ]
version="$(field version)"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
cache="$repo/Livraison/releases/$version"
receipt="$cache/VerifiedRelease.json"
read_receipt() { /usr/bin/plutil -extract "$1" raw -o - "$receipt"; }
[ "$(read_receipt commit)" = "$expected" ]
[ "$(read_receipt version)" = "$version" ]
[ "$(read_receipt build)" = "$(field build)" ]
[ "$(read_receipt bundleIdentifier)" = fr.arkemys.kino ]
[ "$(read_receipt archive)" = "Kino-$version-arm64.zip" ]
actual="$(/usr/bin/shasum -a 256 "$cache/Kino-$version-arm64.zip")"
[ "${actual%% *}" = "$(read_receipt sha256)" ]
/bin/cat "$receipt"
REMOTE
field() { /usr/bin/plutil -extract "$1" raw -o - "$KINO_UPDATE_TEMP/VerifiedRelease.json"; }
[ "$(field schemaVersion)" = 1 ] && [ "$(field id)" = kino ] && [ "$(field bundleIdentifier)" = fr.arkemys.kino ] || fail "Wrong published identity"
[ "$(field commit)" = "$KINO_EXPECTED_COMMIT" ] || fail "Published commit does not match"
KINO_UPDATE_VERSION="$(field version)"
KINO_UPDATE_BUILD="$(field build)"
KINO_UPDATE_SHA256="$(field sha256)"
KINO_UPDATE_SIZE="$(field size)"
[[ "$KINO_UPDATE_VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "Invalid release version"
[[ "$KINO_UPDATE_BUILD" =~ ^[0-9]+$ ]] && [[ "$KINO_UPDATE_SIZE" =~ ^[0-9]+$ ]] && [[ "$KINO_UPDATE_SHA256" =~ ^[0-9a-f]{64}$ ]] || fail "Invalid release integrity metadata"
KINO_UPDATE_ARCHIVE="Kino-$KINO_UPDATE_VERSION-arm64.zip"
[ "$(field archive)" = "$KINO_UPDATE_ARCHIVE" ] || fail "Invalid archive name"
echo "Kino: downloading verified version ${KINO_UPDATE_VERSION}..."
"${KINO_SSH[@]}" "/bin/cat '$KINO_UPDATE_SOURCE/Livraison/releases/$KINO_UPDATE_VERSION/$KINO_UPDATE_ARCHIVE'" < /dev/null > "$KINO_UPDATE_TEMP/$KINO_UPDATE_ARCHIVE"
[ "$(/usr/bin/stat -f %z "$KINO_UPDATE_TEMP/$KINO_UPDATE_ARCHIVE")" = "$KINO_UPDATE_SIZE" ] || fail "Archive size mismatch"
(
  cd "$KINO_UPDATE_TEMP"
  printf '%s  %s\n' "$KINO_UPDATE_SHA256" "$KINO_UPDATE_ARCHIVE" | /usr/bin/shasum -a 256 -c -
)
/usr/bin/ditto -x -k "$KINO_UPDATE_TEMP/$KINO_UPDATE_ARCHIVE" "$KINO_UPDATE_TEMP/unpacked"
KINO_UPDATE_APP="$KINO_UPDATE_TEMP/unpacked/Kino.app"
[ ! -L "$KINO_UPDATE_APP" ] || fail "Application is a symbolic link"
/usr/bin/codesign --verify --deep --strict "$KINO_UPDATE_APP"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$KINO_UPDATE_APP/Contents/Info.plist"; }
[ "$(plist CFBundleIdentifier)" = fr.arkemys.kino ] && [ "$(plist CFBundleExecutable)" = Kino ] || fail "Downloaded app identity mismatch"
[ "$(plist CFBundleShortVersionString)" = "$KINO_UPDATE_VERSION" ] && [ "$(plist CFBundleVersion)" = "$KINO_UPDATE_BUILD" ] || fail "Downloaded app version/build mismatch"
[ "$(plist LSMinimumSystemVersion)" = "$(field minimumSystemVersion)" ] || fail "Minimum system version mismatch"
KINO_UPDATE_HELPER="$KINO_UPDATE_APP/Contents/MacOS/maj-kino"
/usr/bin/codesign --verify --strict "$KINO_UPDATE_HELPER"
KINO_HELPER_SIGNATURE="$(/usr/bin/codesign --display --verbose=2 "$KINO_UPDATE_HELPER" 2>&1)"
case "$KINO_HELPER_SIGNATURE" in *$'\nIdentifier=fr.arkemys.kino.updater\n'*) ;; *) fail "Downloaded helper identity mismatch" ;; esac
if [ "$KINO_VERIFY_ONLY" = true ]; then
  echo "Kino $KINO_UPDATE_VERSION: release, archive and signed app verified; nothing installed."
  exit 0
fi
echo "Kino: installing in /Applications and relaunching..."
"$KINO_UPDATE_HELPER" --install-from "$KINO_UPDATE_APP" < /dev/null
echo "Kino $KINO_UPDATE_VERSION: update completed."
