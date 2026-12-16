#!/bin/bash
set -euo pipefail
KINO_INSTALL_SOURCE="$(cd "$(dirname "$0")" && pwd)"
exec "$KINO_INSTALL_SOURCE/Kino.app/Contents/MacOS/maj-kino" --install-from "$KINO_INSTALL_SOURCE/Kino.app"
