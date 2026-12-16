#!/bin/bash
# provable check `views`: the views `view_cost` measures, one file each in $OUT, named for the step
# (`view_cost.<name>`). A file is sourced by Kit/provable/view_cost.sh: ARGS, the test copy's launch
# arguments that open the view; PREFS, its preferences (`key=type:value`, written to the test
# copy's own suite) — a module that is off by default is turned on for its own views.
set -euo pipefail
: "${OUT:?the check declares outputs OUT}"

on_by_default="Battery CPU Disk Network Provable RAM"
off_by_default="Bluetooth Clock GPU Sensors"
for module in $on_by_default $off_by_default; do
    prefs=""
    case " $off_by_default " in *" $module "*) prefs="${module}_state=-bool:true" ;; esac
    # The popup, pinned open (`--open-popup`), and the module's settings page, which shows its preview.
    printf 'ARGS="--no-preview --open-popup %s"\nPREFS="%s"\n' "$module" "$prefs" > "$OUT/popup_$module"
    printf 'ARGS="--open-settings %s"\nPREFS="%s"\n' "$module" "$prefs" > "$OUT/settings_$module"
done
printf 'ARGS="--open-settings Dashboard"\nPREFS=""\n' > "$OUT/settings_Dashboard"
# Every module's portal in one popup: the "Combined modules" menu-bar item, an option.
printf 'ARGS="--no-preview --open-popup Combined"\nPREFS="CombinedModules=-bool:true"\n' > "$OUT/popup_Combined"
ls "$OUT"
