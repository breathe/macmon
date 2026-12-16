#!/bin/bash
# provable check `toolchain` (generates, always): writes the pin of this Mac's Xcode, exactly as
# Kit/provable/toolchain should read. provable fails the check when the committed file differs and
# `provable update toolchain` writes it; the other checks need this one, so they never run under
# an Xcode their key doesn't name. Runs on every `provable check`, so it stays cheap (two lookups).
set -euo pipefail

: "${GENERATED:?the check declares generates GENERATED}"
xcode=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' "$(xcode-select -p)/../version.plist")
sdk=$(xcrun --sdk macosx --show-sdk-version)

mkdir -p "$GENERATED/Kit/provable"
cat > "$GENERATED/Kit/provable/toolchain" <<EOF
# The host toolchain macmon's provable checks build with. provable's keys see only the flake, not
# the Mac, so this file is what makes an Xcode or SDK upgrade run the checks again: the toolchain
# check fails when this Mac differs, and \`provable update toolchain\` rewrites these lines, which
# moves every check's key once committed. The signing team comes from the project (DEVELOPMENT_TEAM).
xcode $xcode
sdk $sdk
EOF
