#!/bin/bash
# provable check `unit_tests`: runs the hosted unit tests (the Tests target) against the build
# check's products, from the writable copy provable makes of them (`copies`). The helper tests talk
# to the installed privileged helper, which is state on this Mac outside the check's key.
set -euo pipefail

: "${BUILD:?the check consumes BUILD}"

xctestrun=$(/bin/ls "$BUILD"/*.xctestrun | /usr/bin/head -1)
xcodebuild test-without-building -xctestrun "$xctestrun" -destination 'platform=macOS' \
    -only-testing:Tests -derivedDataPath "$TMPDIR/derived" -resultBundlePath "$TMPDIR/result.xcresult"
