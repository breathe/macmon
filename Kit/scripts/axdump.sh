#!/bin/sh
# Builds Kit/scripts/axdump.swift (signed, at a fixed path so an Accessibility grant survives
# rebuilds) and runs it: Kit/scripts/axdump.sh <pid> [min-share-percent]
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT="$HOME/Library/Developer/macmon-tools/axdump"
mkdir -p "$(dirname "$OUT")"
if [ ! -x "$OUT" ] || [ "$ROOT/Kit/scripts/axdump.swift" -nt "$OUT" ]; then
    swiftc -O "$ROOT/Kit/scripts/axdump.swift" -o "$OUT"
    # Sign with the project's team (never another team's certificate in the keychain).
    TEAM=$(sed -n 's/.*"DEVELOPMENT_TEAM": "\([A-Z0-9]*\)".*/\1/p' "$ROOT/Stats.xcodeproj/project.xcproj" | head -1)
    IDENTITY=""
    for hash in $(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2}'); do
        if security find-certificate -a -Z -p | awk -v h="$hash" '/^SHA-1 hash:/ {keep = ($3 == h)} keep' |
            openssl x509 -noout -subject 2>/dev/null | grep -q "OU *= *$TEAM"; then IDENTITY=$hash; break; fi
    done
    [ -n "$IDENTITY" ] || { echo "no Apple Development certificate for team $TEAM" >&2; exit 1; }
    codesign --force -s "$IDENTITY" --identifier net.breatheoften.macstats.axdump "$OUT"
fi
exec "$OUT" "$@"
