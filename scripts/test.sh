#!/bin/bash
# Runs the unit tests. With the Command Line Tools only (no Xcode), the Swift Testing path has to be set explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/sdk.sh
if xcode-select -p | grep -q CommandLineTools; then
  F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L"
else
  exec swift test
fi
