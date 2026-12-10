#!/bin/bash
# One-line install of the latest AttachBar release:
#   curl -fsSL https://raw.githubusercontent.com/h12302286/AttachBar/main/scripts/install.sh | bash
# Downloads the newest release, puts AttachBar into /Applications and opens it. Nothing else is changed.
set -euo pipefail
REPO="${ATTACHBAR_REPO:-h12302286/AttachBar}"

if [ "$(uname)" != "Darwin" ]; then echo "AttachBar runs on macOS only."; exit 1; fi
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$MAJOR" -lt 14 ]; then echo "AttachBar needs macOS 14 (Sonoma) or newer."; exit 1; fi

echo "Looking up the latest release of $REPO …"
URL="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
  | grep -o '"browser_download_url": *"[^"]*\.zip"' | head -1 | sed 's/.*"\(https[^"]*\)"/\1/')"
if [ -z "$URL" ]; then echo "No release found. Build from source instead (see README)."; exit 1; fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Downloading $(basename "$URL") …"
curl -fL --progress-bar "$URL" -o "$TMP/AttachBar.zip"
ditto -x -k "$TMP/AttachBar.zip" "$TMP"

if pgrep -x AttachBar >/dev/null; then echo "Quitting the running AttachBar …"; pkill -x AttachBar || true; sleep 1; fi
rm -rf /Applications/AttachBar.app
ditto "$TMP/AttachBar.app" /Applications/AttachBar.app
# Downloaded with curl, so macOS does not block the first launch of this open-source (not notarized) build
xattr -dr com.apple.quarantine /Applications/AttachBar.app 2>/dev/null || true

echo "Installed to /Applications/AttachBar.app. Opening it, the setup guide takes it from here."
open /Applications/AttachBar.app
