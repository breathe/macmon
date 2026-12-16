#!/bin/bash
# provable check `release`: builds macmon (Release, signed) with DerivedData in the `release`
# cache slot and stores the app as the check's output. Kit/scripts/install.sh installs that output;
# the idle-cost check will measure it.
set -euo pipefail

: "${DERIVED:?the check declares cache DERIVED}" "${OUT:?the check declares outputs OUT}"

xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Release \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" build -quiet

/usr/bin/ditto "$DERIVED/Build/Products/Release/macmon.app" "$OUT/macmon.app"
/usr/bin/du -sh "$OUT"
