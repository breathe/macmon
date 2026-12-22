#!/bin/bash
# provable check `view_cost`, a family: one step per view `views` lists (`view_cost.popup_CPU`,
# `view_cost.settings_Network`, ...). Measures what the app costs while one view showing more
# detail is open: launches the release check's app as idle_cost does (`--ui-testing`, launched
# with `open`), with that view's preferences and the arguments that open it and hold it open (a
# pinned popup, or the settings window on a page), lets it settle, records it for 60 s and fails
# when the view closed or the reading is over its line in Kit/provable/view_budget (a view with no
# line yet is only reported). Like idle_cost it needs the display on, the screen unlocked and
# nobody at the Mac; otherwise it exits 75 ("not now", `notNow`). It runs only when named
# (`on.named`): `provable prove view_cost`, or one member by its name.
set -euo pipefail

: "${RELEASE:?the check consumes RELEASE}" "${OUT:?the check declares outputs OUT}" "${VIEW:?the family sets VIEW}"
settle=20 seconds=60
app="$RELEASE/macmon.app/Contents/MacOS/macmon"
view=$(basename "$VIEW")
ARGS="" PREFS=""
# shellcheck source=/dev/null
source "$VIEW"
suite=net.breatheoften.macstats.uitesting

pid= awake=
not_now=75
summary="${SUMMARY:-/dev/null}"
say() { echo "$1" >&2; echo "$1" > "$summary"; }
# Stops the test copy (not this script's child, launched by `open`): waits for it to go.
stop_copy() {
    [[ -n "$pid" ]] || return 0
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    pid=
}
finish() {
    stop_copy
    [[ -n "$awake" ]] && { kill "$awake" 2>/dev/null || true; wait "$awake" 2>/dev/null || true; }
    return 0
}
trap finish EXIT
# shellcheck source=Kit/provable/census.sh
source Kit/provable/census.sh

idle_seconds() {
    /usr/bin/python3 -c 'import ctypes; f = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics").CGEventSourceSecondsSinceLastEventType; f.restype = ctypes.c_double; f.argtypes = [ctypes.c_int32, ctypes.c_uint32]; print(int(f(0, 0xFFFFFFFF)))'
}
away=60

"$app" record --pid $$ --seconds 1 --out "$OUT/precondition.json" >/dev/null
if ! /usr/bin/python3 -c 'import json, sys; h = json.load(open(sys.argv[1]))["host"]; sys.exit(h["displayAsleep"] or h["screenLocked"])' "$OUT/precondition.json"; then
    say "not now: the display is asleep or the screen locked"
    exit "$not_now"
fi
rm -f "$OUT/precondition.json"
idle=$(idle_seconds)
if (( idle < away )); then
    say "not now: someone is using the Mac (input ${idle} s ago, under ${away} s)"
    exit "$not_now"
fi

# The test copy's own preferences: cleared, then this view's (`--keep-preferences` keeps them).
/usr/bin/defaults delete "$suite" >/dev/null 2>&1 || true
/usr/bin/defaults write "$suite" setupProcess -bool true
for pref in $PREFS; do
    key=${pref%%=*} value=${pref#*=}
    /usr/bin/defaults write "$suite" "$key" "${value%%:*}" "${value#*:}"
done

# As idle_cost: hold the display on, launch through LaunchServices (not a child, which would take
# on `due`'s background task policy).
/usr/bin/caffeinate -d -t $((settle + seconds + 60)) &
awake=$!
alone "before the measurement" || exit 1
# shellcheck disable=SC2086 # ARGS is a list of arguments
/usr/bin/open -n -g "$RELEASE/macmon.app" --args --ui-testing --keep-preferences $ARGS
for _ in $(seq 50); do
    pid=$(/usr/bin/pgrep -n -f "^$app --ui-testing" || true)
    [[ -n "$pid" ]] && break
    sleep 0.1
done
[[ -n "$pid" ]] || { echo "macmon did not start" >&2; exit 1; }
sleep "$settle"
kill -0 "$pid" 2>/dev/null || { echo "macmon exited during startup" >&2; exit 1; }
"$app" record --pid "$pid" --seconds "$seconds" --out "$OUT/recording.json"
idle=$(idle_seconds)
if (( idle < settle + seconds )); then
    say "not now: someone used the Mac during the measurement (input ${idle} s ago)"
    exit "$not_now"
fi
alone "during the measurement" || exit 1
# The test copy goes, and leaves nothing behind (census.sh).
measured=$pid
stop_copy
census || exit 1

# The verdict: the view open in every sample, the reading as measure events, and the budget
# (Kit/provable/view_budget: `<view> <measure> <limit>` lines; none for this view: only reported).
/usr/bin/python3 - "$OUT/recording.json" "$measured" "$view" Kit/provable/view_budget "$not_now" "$summary" <<'PY'
import fcntl, json, os, sys, time
recording, pid, view = json.load(open(sys.argv[1])), int(sys.argv[2]), sys.argv[3]
def say(line):
    with open(sys.argv[6], "w") as f: f.write(line + "\n")
for host in (recording["host"], recording["hostAtEnd"]):
    if host["displayAsleep"] or host["screenLocked"]:
        print("not now: the display went to sleep or the screen was locked during the recording", file=sys.stderr)
        say("not now: the display slept or the screen locked during the recording")
        sys.exit(int(sys.argv[5]))
app = next((p for p in recording["processes"] if p["pid"] == pid), None)
if not app or not app.get("summary"):
    say("no samples of macmon's process")
    sys.exit("no samples of macmon's process")
if not all(sample["windows"] > 0 for sample in app["samples"]):
    say(f"{view} did not stay open")
    sys.exit(f"{view} did not stay open: some samples show no window of the test app")
s = app["summary"]
reading = {"million_instructions_per_second": s.get("millionInstructionsPerSecond"),
           "cpu_percent": s["cpuPercent"], "wakeups_per_second": s.get("wakeupsPerSecond")}
units = {"million_instructions_per_second": "M/s", "cpu_percent": "%", "wakeups_per_second": "/s"}
channel = os.environ.get("PROVABLE_EVENTS")
if channel:
    with open(channel, "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        for name, value in reading.items():
            if value is None: continue
            f.write(json.dumps({"at_ms": int(time.time() * 1000),
                                "event": {"kind": "measure", "name": name, "value": round(value, 3), "unit": units[name]}}) + "\n")
        f.flush()
        fcntl.flock(f, fcntl.LOCK_UN)
budget = {}
if os.path.exists(sys.argv[4]):
    for line in open(sys.argv[4]):
        words = line.split("#")[0].split()
        if len(words) == 3 and words[0] == view:
            budget[words[1]] = float(words[2])
line = (f"{view}: {reading['million_instructions_per_second'] or 0:.1f} M instr/s · "
        f"{reading['cpu_percent']:.2f}% CPU · {reading['wakeups_per_second'] or 0:.1f} wakeups/s")
say(line + ("" if budget else " (no budget yet)"))
print(line + f", peak {s['peakCPUPercent']:.2f}%, {s['footprintMax'] / 1e6:.0f} MB" + ("" if budget else "; no budget yet, only reported"))
over = [f"{name} {reading[name]:.2f} > {limit:g}" for name, limit in budget.items() if (reading.get(name) or 0) > limit]
if over:
    sys.exit("over budget: " + "; ".join(over))
PY
