#!/bin/bash
# xcodebuild in a provable check's environment and cache slot, for one-off commands that aren't
# checks (a single test, a clean): reuses the slot's DerivedData instead of making another.
#   nix run --inputs-from . provable#provable -- run build -- Kit/provable/xcodebuild.sh \
#       test -scheme Stats -only-testing:Tests/GPUTests
# Unrecorded: `provable check` is what counts. Runs with the check's host environment (PATH, HOME).
set -euo pipefail

: "${DERIVED:?run through a check that declares cache DERIVED (build or release)}"
exec xcodebuild -project Stats.xcodeproj -destination 'platform=macOS' -derivedDataPath "$DERIVED" "$@"
