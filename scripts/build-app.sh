#!/bin/bash
# Builds AttachBar.app from the Swift package and signs it.
#
#   scripts/build-app.sh               build/AttachBar.app (signed with "AttachBar Local Signing" if present, else ad-hoc)
#   scripts/build-app.sh --install     same, then copies it to /Applications and opens it
#
# Environment:
#   SIGN_IDENTITY="<name>"   sign with this certificate ("-" = ad-hoc)
#   UNIVERSAL=1              build for Apple silicon and Intel (needs Xcode)
#   VERSION=1.2.3            write this version into Info.plist
#   DIAGNOSTICS=1            include the diagnostic flags (--eval, --…-debug); never for releases
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/sdk.sh

# Use the local certificate automatically when it exists: only then do Accessibility, Calendar and Contacts
# permissions survive rebuilds (ad-hoc signatures change with every build).
if [ -z "${SIGN_IDENTITY:-}" ] && security find-identity -v -p codesigning 2>/dev/null | grep -qF '"AttachBar Local Signing"'; then
  SIGN_IDENTITY="AttachBar Local Signing"
fi

if [ -n "${SIGN_IDENTITY:-}" ] && [ "$SIGN_IDENTITY" != "-" ] \
   && ! security find-identity -v -p codesigning | grep -qF "\"$SIGN_IDENTITY\""; then
  echo "Error: signing certificate \"$SIGN_IDENTITY\" not found. Available:"
  security find-identity -v -p codesigning
  echo "Create one (see README, 'Keep permissions across rebuilds') or build ad-hoc without SIGN_IDENTITY."
  exit 1
fi

ARCHS=()
if [ "${UNIVERSAL:-}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
FLAGS=()
if [ "${DIAGNOSTICS:-}" = "1" ]; then FLAGS=(-Xswiftc -DDIAGNOSTICS); fi
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} ${FLAGS[@]+"${FLAGS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path)/AttachBar"

APP=build/AttachBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AttachBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
fi

IDENTITY="${SIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
  echo "Note: ad-hoc signed. After every rebuild, Accessibility has to be granted again."
  echo "      With SIGN_IDENTITY=\"<certificate>\" the permission survives rebuilds."
fi
# Hardened Runtime: no code injection into AttachBar (it holds Accessibility and Full Disk Access)
codesign --force --options runtime --entitlements Resources/AttachBar.entitlements \
  --sign "$IDENTITY" --identifier local.attachbar.AttachBar "$APP"
codesign --verify --verbose=1 "$APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x AttachBar 2>/dev/null || true
  rm -rf /Applications/AttachBar.app
  ditto "$APP" /Applications/AttachBar.app
  echo "Installed: /Applications/AttachBar.app"
  open /Applications/AttachBar.app
else
  echo "Done: $APP"
fi
