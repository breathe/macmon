#!/usr/bin/env bash
# provable check `invariants`: CLAUDE.md's rules that the source itself can show, checked on every
# commit. Searches the app's sources (not the tests) and fails naming each line that breaks one.
set -euo pipefail

sources=(Kit Modules SMC Stats Widgets)
failed=0

# matches <pattern> [allowed file...]: lines matching the pattern outside the allowed files.
matches() {
    local pattern=$1
    shift
    local found
    found=$(grep -rnE --include='*.swift' --include='*.m' --include='*.c' --include='*.h' "$pattern" "${sources[@]}" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)
    for allowed in "$@"; do
        found=$(printf '%s\n' "$found" | grep -v "^$allowed:" || true)
    done
    printf '%s' "$found"
}

rule() {
    local name=$1 found=$2
    if [[ -n "$found" ]]; then
        echo "invariant broken: $name"
        printf '%s\n' "$found" | sed 's/^/  /'
        failed=1
    else
        echo "ok: $name"
    fi
}

# 9. Observe, never control. Keep-awake (Kit/plugins/KeepAwake.swift) is the one exception: it alone
# holds power requests or sets brightness, and only requests that let the lid and Sleep still sleep.
rule "power requests and brightness only in Kit/plugins/KeepAwake.swift" \
    "$(matches 'IOPMAssertion|IOPMSet|IOPMSleep|IOPMSchedule|DisplayServices' Kit/plugins/KeepAwake.swift)"
rule "nothing stops sleep on lid close or Sleep, or changes power settings" \
    "$(matches 'PreventSystemSleep|IOPMSetPMPreferences|IOPMSetSystemPowerSetting|IOPMSleepSystem|IOPMSchedulePowerEvent|disablesleep|pmset')"
# Copying new screenshots (Kit/plugins/ScreenshotClipboard.swift) is the other exception: it alone
# writes the clipboard on its own; elsewhere only a user's click copies (the Clock popup's dates,
# the Provable popup's approve commands and log paths).
rule "the clipboard is written only by Kit/plugins/ScreenshotClipboard.swift or a click" \
    "$(matches 'NSPasteboard' Kit/plugins/ScreenshotClipboard.swift Modules/Clock/popup.swift Modules/Provable/popup.swift)"
# Registrations (the helper daemon, the login item) are asked about only by the installed copy:
# asking moves macOS's record to the copy that asks (Kit/helpers.swift guards each with atPlace).
rule "registrations asked about only in Kit/helpers.swift and the health command" \
    "$(matches 'SMAppService' Kit/helpers.swift Stats/HealthCommand.swift)"
# The SMC client's selectors are all reads (SMC/smc.swift); a write selector would be 6.
rule "no SMC writes" "$(grep -rnE 'case write|writeBytes *= *6|kSMCWrite' SMC || true)"

# 4. No spawning tools to read data. The exceptions: relaunching the app, and `macmon keep-awake --
# command`, which runs the user's own command.
rule "processes spawned only to relaunch the app or run keep-awake's command" \
    "$(matches 'Process\(\)|NSTask|posix_spawn|popen\(|[^a-zA-Z_.]system\(' Kit/helpers.swift Stats/KeepAwakeCommand.swift)"

# 1 and 2. No phone-home: the only outbound connections are the Network module's connectivity check.
rule "outbound connections only in the Network module's connectivity check" \
    "$(matches 'URLSession|NWConnection|CFStream|URLRequest|socket\(' Modules/Net/readers.swift)"

exit "$failed"
