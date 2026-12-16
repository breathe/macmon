# Sourced by idle_cost.sh and view_cost.sh, after they stop their test copy: at most one macmon
# that isn't a test copy runs (the installed app, from its agent), and no test copy (`--ui-testing`)
# is left behind. Either is a failure that names each process: pid, start time, arguments. It
# doesn't stop any: what started an extra copy is the finding (Stats/SingleInstance.swift).
census() {
    # A copy macOS starts as a test copy quits (MenuBarAgent's relaunch) exits on its own at once;
    # give it, and the test copy's own exit, a moment.
    sleep 3
    # The app's processes: GUI copies, not the command-line uses of its binary (record, health...).
    local rows apps tests
    rows=$(/bin/ps -axo pid=,lstart=,args= | /usr/bin/grep -E '/macmon\.app/Contents/MacOS/macmon( |$)' \
        | /usr/bin/grep -vE '/MacOS/macmon (record|health|trace|keep-awake|--root)( |$)' || true)
    apps=$(printf '%s\n' "$rows" | /usr/bin/grep -v -- '--ui-testing' | /usr/bin/grep -c . || true)
    tests=$(printf '%s\n' "$rows" | /usr/bin/grep -c -- '--ui-testing' || true)
    if (( apps > 1 || tests > 0 )); then
        echo "macmon census after the step: $apps copies that aren't test copies (at most 1), $tests test copies left (none):" >&2
        printf '%s\n' "$rows" >&2
        say "census: $apps macmons running, $tests test copies left"
        return 1
    fi
}
