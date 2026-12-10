#!/bin/bash
# Builds a release: build/AttachBar-<version>.dmg (drag to Applications) and build/AttachBar-<version>.zip
# (used by install.sh). Usage: VERSION=1.0.0 scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)}"
export VERSION
scripts/build-app.sh

STAGE="$(mktemp -d)"
ditto build/AttachBar.app "$STAGE/AttachBar.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read me first.txt" <<'TXT'
1. Drag AttachBar into Applications.
2. Open AttachBar from Applications. macOS says it cannot verify the developer (the app is open source and
   not notarized): open System Settings > Privacy & Security, scroll down and click "Open Anyway".
3. The setup guide opens and walks you through the rest.
TXT
rm -f "build/AttachBar-$VERSION.dmg" "build/AttachBar-$VERSION.zip"
hdiutil create -volname "AttachBar $VERSION" -srcfolder "$STAGE" -ov -format UDZO "build/AttachBar-$VERSION.dmg" >/dev/null
ditto -c -k --keepParent build/AttachBar.app "build/AttachBar-$VERSION.zip"
rm -rf "$STAGE"
shasum -a 256 "build/AttachBar-$VERSION.dmg" "build/AttachBar-$VERSION.zip"
echo "Done: build/AttachBar-$VERSION.dmg, build/AttachBar-$VERSION.zip"
