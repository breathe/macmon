#!/bin/bash
# provable check `idle_cost`: launches the release check's app with default settings (`--ui-testing`:
# its own preferences and database, nothing of the installed app's), lets it settle, records it at
# rest with its own recorder (`macmon record`) and fails when it is over Kit/provable/budget.
# The recording is the check's output. It needs the display on and the screen unlocked: macmon
# pauses while either is off, so a reading then would measure nothing. And it needs nobody at the
# Mac: what someone does changes the values macmon redraws, so the reading would not be of macmon
# at rest. When the display is asleep, the screen locked, or there was keyboard or mouse input in
# the last minute or during the recording, it exits 75: the check declares `notNow = 75`
# (flake.nix), so provable records "could not measure now" rather than a failure, and stores
# no pass: run it again later. It runs only when named (`on.named`: `provable prove idle_cost`), not
# on a schedule and not as part of admitting a commit.
set -euo pipefail

: "${RELEASE:?the check consumes RELEASE}" "${OUT:?the check declares outputs OUT}"
# Nothing of provable's runs beside it: the check declares `exclusive = true` (flake.nix).
settle=20 seconds=60
app="$RELEASE/macmon.app/Contents/MacOS/macmon"
budget_cpu=$(awk '$1 == "cpu_percent" {print $2}' Kit/provable/budget)
budget_wakeups=$(awk '$1 == "wakeups_per_second" {print $2}' Kit/provable/budget)
budget_instructions=$(awk '$1 == "million_instructions_per_second" {print $2}' Kit/provable/budget)

# The installed macmon stays as it is: the check borrows it running (`borrows`, flake.nix), so
# provable asks its health before and after and no deployment swaps it during the measurement.
# The reading is per process, and a click on either copy's items fails the check below ("not at
# rest") when it opens the test copy's window.
pid= awake=
not_now=75
# One line for provable to keep with the step whatever its outcome (`summary = "SUMMARY"`,
# flake.nix): the reading, or why there is none.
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
    return 0  # keeps the script's own exit status (a false test last would make it 1 under -e)
}
trap finish EXIT
# shellcheck source=Kit/provable/census.sh
source Kit/provable/census.sh

# Seconds since the last keyboard or mouse input in this login session (CoreGraphics' public
# count, the one HIDIdleTime gives).
idle_seconds() {
    /usr/bin/python3 -c 'import ctypes; f = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics").CGEventSourceSecondsSinceLastEventType; f.restype = ctypes.c_double; f.argtypes = [ctypes.c_int32, ctypes.c_uint32]; print(int(f(0, 0xFFFFFFFF)))'
}
away=60

# First, whether the Mac is in use: the recorder's own reading of the display and the lock (the
# same the verdict reads), over a second of this script, and recent input.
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

# Keep the display from sleeping mid-run, and nothing more: caffeinate -d holds only the
# display-sleep request. macmon's own keep-awake --screen also says "the user is active" each
# minute, which puts the whole Mac in its active state and measurably raises what macmon redraws
# (about +7 M instructions/s), so it would skew the reading. It can't unlock a screen that is
# already locked; the verdict below still rejects that.
/usr/bin/caffeinate -d -t $((settle + seconds + 60)) &
awake=$!
# Launched through LaunchServices, as an app, not as this script's child: a child takes on the
# task policy of whatever started the check, and `provable due` ran it from a launch agent with
# ProcessType Background, whose throttling (slow cores, coarser timers) reads as half again the
# CPU and wakeups of the same build at the same moment (1.5-1.7% and 11-12/s against 0.6-0.8% and
# 6-7/s, Dec 9 2026). The installed macmon runs from its own agent as an interactive process.
/usr/bin/open -n -g "$RELEASE/macmon.app" --args --ui-testing --no-preview
for _ in $(seq 50); do
    pid=$(/usr/bin/pgrep -n -f "^$app --ui-testing" || true)
    [[ -n "$pid" ]] && break
    sleep 0.1
done
[[ -n "$pid" ]] || { echo "macmon did not start" >&2; exit 1; }
sleep "$settle"
kill -0 "$pid" 2>/dev/null || { echo "macmon exited during startup" >&2; exit 1; }
# What was measured, as the menu bar showed it (needs Screen Recording for whatever runs
# provable; skipped without it).
width=$(system_profiler SPDisplaysDataType 2>/dev/null | awk '/Main Display: Yes/ {main=1} /UI Looks like/ && !found {w=$4; found=1} END {print w}')
screencapture -x -R "0,0,${width:-1728},30" "$OUT/menubar.png" 2>/dev/null || echo "no menu-bar screenshot (no Screen Recording permission)"
"$app" record --pid "$pid" --name net.breatheoften.macstats.SMC.Helper --seconds "$seconds" --out "$OUT/recording.json"
idle=$(idle_seconds)
if (( idle < settle + seconds )); then
    say "not now: someone used the Mac during the measurement (input ${idle} s ago)"
    exit "$not_now"
fi
# The test copy goes, and with it nothing else may stay: one macmon, no test copy (census.sh).
measured=$pid
stop_copy
census || exit 1

# The verdict, from the recording (macmon's own process; the helper is shared with any installed
# macmon, so it is recorded but not budgeted).
/usr/bin/python3 - "$OUT/recording.json" "$measured" "$budget_cpu" "$budget_wakeups" "$budget_instructions" "$not_now" "$summary" <<'EOF'
import json, sys
recording, pid = json.load(open(sys.argv[1])), int(sys.argv[2])
budget_cpu, budget_wakeups, budget_instructions = float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
def say(line):
    with open(sys.argv[7], "w") as f: f.write(line + "\n")
for host in (recording["host"], recording["hostAtEnd"]):
    if host["displayAsleep"] or host["screenLocked"]:
        print("not now: the display went to sleep or the screen was locked during the recording "
              "(macmon pauses then); measured again when the Mac is in use", file=sys.stderr)
        say("not now: the display slept or the screen locked during the recording")
        sys.exit(int(sys.argv[6]))
app = next((p for p in recording["processes"] if p["pid"] == pid), None)
if not app or not app.get("summary"):
    say("no samples of macmon's process")
    sys.exit("no samples of macmon's process")
if any(sample["windows"] > 0 for sample in app["samples"]):
    say("not at rest: a window or popup of the test app was open")
    sys.exit("not at rest: a window or popup of the test app was open during the recording "
             "(someone clicked its menu-bar item?); run again without touching it")
s = app["summary"]
say(f"{s.get('millionInstructionsPerSecond') or 0:.1f} M instr/s (budget {budget_instructions:g}) · "
    f"{s['cpuPercent']:.2f}% CPU · {s.get('wakeupsPerSecond') or 0:.1f} wakeups/s")
print(f"macmon at rest: {s.get('millionInstructionsPerSecond') or 0:.1f} M instructions/s (budget {budget_instructions}), "
      f"{s['cpuPercent']:.2f}% CPU (budget {budget_cpu}), peak {s['peakCPUPercent']:.2f}%, "
      f"{s.get('wakeupsPerSecond') or 0:.1f} wakeups/s (budget {budget_wakeups}), {s['footprintMax'] / 1e6:.0f} MB")
# The reading as measure events on provable's channel (`PROVABLE_EVENTS`), pass or fail, so a
# `Measure: <name> down` claim is judged from readings; names stay the same from run to run. No
# channel (run by hand): nothing is sent.
import fcntl, os, time
channel = os.environ.get("PROVABLE_EVENTS")
if channel:
    measures = [("million_instructions_per_second", s.get("millionInstructionsPerSecond"), "M/s"),
                ("cpu_percent", s["cpuPercent"], "%"),
                ("wakeups_per_second", s.get("wakeupsPerSecond"), "/s")]
    with open(channel, "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        for name, value, unit in measures:
            if value is None: continue
            f.write(json.dumps({"at_ms": int(time.time() * 1000),
                                "event": {"kind": "measure", "name": name, "value": round(value, 3), "unit": unit}}) + "\n")
        f.flush()
        fcntl.flock(f, fcntl.LOCK_UN)
for p in recording["processes"]:
    if p["pid"] != pid and p.get("summary"):
        print(f"  also recorded: {p['name']} {p['summary']['cpuPercent']:.2f}% CPU")
failed = []
if s.get("millionInstructionsPerSecond") is None: failed.append("no instruction count recorded")
elif s["millionInstructionsPerSecond"] > budget_instructions: failed.append(f"instructions {s['millionInstructionsPerSecond']:.1f} M/s > {budget_instructions} M/s")
if s["cpuPercent"] > budget_cpu: failed.append(f"CPU {s['cpuPercent']:.2f}% > {budget_cpu}%")
if (s.get("wakeupsPerSecond") or 0) > budget_wakeups: failed.append(f"wakeups {s['wakeupsPerSecond']:.1f}/s > {budget_wakeups}/s")
if failed:
    sys.exit("over budget: " + "; ".join(failed))
EOF
