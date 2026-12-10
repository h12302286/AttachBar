# Sourced by build-app.sh and test.sh.
# Command Line Tools only: newer macOS SDKs (27 and up) need a SwiftUI macro plugin that only Xcode
# ships. In that case build against the newest older SDK that is installed.
if [ -z "${SDKROOT:-}" ] && xcode-select -p | grep -q CommandLineTools; then
  CLT=/Library/Developer/CommandLineTools
  if ! ls "$CLT/usr/lib/swift/host/plugins" 2>/dev/null | grep -qi swiftui; then
    OLD="$(ls -d "$CLT"/SDKs/MacOSX2[0-6].*.sdk 2>/dev/null | sort -V | tail -1)"
    if [ -n "$OLD" ]; then
      export SDKROOT="$OLD"
      echo "Note: building against $(basename "$OLD") (the newest SDK needs Xcode for its SwiftUI macros)."
    fi
  fi
fi
