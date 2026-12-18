#!/bin/sh
# Installs the provable `release` check's app (Release, signed with the project's team) into
# /Applications and relaunches it. The check builds only when the sources changed since its last
# pass, in its own cache slot, so this makes no build folder of its own. With "Start at login" on,
# the login item points at /Applications/macmon.app, so every login then starts whatever was
# installed last. Run from anywhere: Kit/scripts/install.sh

set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DEST="/Applications/macmon.app"
BUNDLE_ID="net.breatheoften.macstats"

cd "$ROOT"
echo "Building macmon (provable prove release)..."
records=$(nix run --inputs-from . provable#provable -- prove release | tee /dev/stderr | sed -n 's/^records: //p')
step=$(ls "$records"/steps/*release*.json | head -1)
outputs=$(plutil -extract output.outputs.path raw -o - "$step")
BUILT="$outputs/macmon.app"
[ -d "$BUILT" ] || { echo "the release check left no $BUILT" >&2; exit 1; }

if pgrep -x macmon >/dev/null; then
    echo "Quitting the running macmon..."
    osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x macmon >/dev/null || break; sleep 0.5; done
    pkill -x macmon 2>/dev/null || true
fi

echo "Installing to $DEST..."
rm -rf "$DEST.new"
ditto "$BUILT" "$DEST.new"   # the store copy is read-only; the installed one is ordinary files
chmod -R u+w "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"

echo "Launching..."
open "$DEST"
echo "Installed $(defaults read "$DEST/Contents/Info" CFBundleShortVersionString) ($(defaults read "$DEST/Contents/Info" CFBundleVersion))."
