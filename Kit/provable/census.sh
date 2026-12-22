# Sourced by idle_cost.sh and view_cost.sh, which borrow the installed macmon stopped (`borrows`,
# flake.nix). Each check is a failure that names the processes: pid, start time, arguments. None
# stops any: what started an extra copy is the finding (Stats/SingleInstance.swift).

# The app's processes: GUI copies, not the command-line uses of its binary (record, health...), nor
# a command that only names it (the program is the first word after the pid and the 5 of lstart).
copies() {
    /bin/ps -axo pid=,lstart=,args= | /usr/bin/grep -E '^ *[0-9]+( +[^ ]+){5} +/[^ ]*/macmon\.app/Contents/MacOS/macmon( |$)' \
        | /usr/bin/grep -vE '/MacOS/macmon (record|health|trace|keep-awake|--root)( |$)' || true
}

# Before the test copy starts, and again once it is recorded and still up: no other macmon runs.
# One macOS relaunched meanwhile stays (nothing else of it runs), so the second look finds it.
alone() {
    local others
    others=$(copies | /usr/bin/grep -v -- '--ui-testing' || true)
    [[ -z "$others" ]] && return 0
    echo "another macmon runs beside the test copy ($1), so the reading would not stand:" >&2
    printf '%s\n' "$others" >&2
    say "another macmon ran beside the test copy ($1)"
    return 1
}

# After the test copy is stopped: none is left behind, and at most one other runs: macOS can
# relaunch the installed app as a test copy quits (MenuBarAgent), after the reading and so harmless
# to it; provable ends that copy when it starts the installed app again.
census() {
    sleep 3 # for the test copy's own exit, and such a relaunch
    local rows apps tests
    rows=$(copies)
    apps=$(printf '%s\n' "$rows" | /usr/bin/grep -v -- '--ui-testing' | /usr/bin/grep -c . || true)
    tests=$(printf '%s\n' "$rows" | /usr/bin/grep -c -- '--ui-testing' || true)
    if (( apps > 1 || tests > 0 )); then
        echo "macmon census after the step: $apps copies that aren't test copies (at most 1), $tests test copies left (none):" >&2
        printf '%s\n' "$rows" >&2
        say "census: $apps macmons running, $tests test copies left"
        return 1
    fi
}
