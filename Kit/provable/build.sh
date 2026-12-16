#!/bin/bash
# provable check `build`: builds macmon and its test bundles (Debug, signed) into the `debug` cache
# slot's DerivedData, and stores the products and the .xctestrun file as the check's outputs for
# the test checks to consume. The working directory is the slot's kept copy of the sources, so the
# build is incremental.
set -euo pipefail

: "${DERIVED:?the check declares cache DERIVED}" "${OUT:?the check declares outputs OUT}"

xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" \
    build-for-testing -quiet

# The .xctestrun file finds the products next to itself (__TESTROOT__), so keep that layout.
products="$DERIVED/Build/Products"
/usr/bin/ditto "$products/Debug" "$OUT/Debug"
/bin/cp "$products"/*.xctestrun "$OUT/"
/usr/bin/du -sh "$OUT"
