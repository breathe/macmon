# CLAUDE.md

**macmon**, a macOS menu-bar system monitor, **derived from [exelban/stats](https://github.com/exelban/stats)
(MIT)** and now developed as its own app; it no longer tracks the original. Background, the change log and the roadmap live in
[FORK.md](FORK.md); keep it current when anything here changes.

## Invariants

1. **No phone-home.** The app never contacts the original author's services or any third party on
   its own: no updater, no cloud/remote monitoring, no telemetry, no NTP, no public-IP lookup.
   Links the user clicks to open in a browser are fine.
2. **Network use must be user-visible and opt-in.** The only automatic traffic allowed is the Network
   module's connectivity check, and only while something shows or uses its result. Ask before adding
   any other outbound traffic.
3. **Sample only what someone is looking at.** Readers whose output only appears in a popup or the
   settings view run only while it is open (`popup`/`preview`/sleep mode on `Reader`). Everything
   pauses while the display sleeps, the screen is locked or the session is switched out
   (`Module.observeIdleState`). All periodic work goes through the shared timer in
   `Kit/plugins/Repeater.swift`; don't add private timers.
4. **No parsing command-line tool output.** Get data from kernel/IOKit APIs (`libproc`, `sysctl`,
   `host_statistics`, IOKit, IOReport) rather than spawning `ps`, `top`, `nettop`, `pmset`,
   `system_profiler` or `curl`. Nothing spawns a tool to read data any more (the generic `process(path:)` helper is gone); keep it that way.
5. **The privileged helper is assumed installed.** Anything needing root (other users' and system
   processes' disk I/O and energy, NetworkStatistics, kdebug tracing) goes through a read-only call
   on the helper (`SMC/Helper`, `Kit/plugins/PrivilegedHelper.swift`). Every helper call is
   read-only, validates its input, and the helper version is bumped when its protocol changes.
   Kernel tracing uses the kernel's one trace buffer, one use at a time, leaves a foreground tracer
   alone, and always switches tracing off and frees the buffer when it ends. A one-off trace
   (`traceFileIO`) lasts at most 30 s. A watch (`watch`, `macmon trace`: provable's observer,
   `SMC/Helper/watch.swift`) lasts only while its caller holds it: until the caller stops it, its
   connection closes, or an hour passes without a renewal (the backstop), and its last line says
   which ended it. It follows the root's descendants and, when the caller names folders, programs
   in them however they were started; with `looks` it also writes the files they ask about without
   opening them, once per process. It writes only to a file the caller opened and passed. Every other helper call
   has a time limit (a helper launchd can't start never replies). Only the installed copy
   (`/Applications/macmon.app`, `SMCHelper.atPlace`) asks macOS about registrations (`SMAppService`:
   the helper, the login item): asking moves macOS's record to the copy that asks, and launchd then
   starts the helper from inside that copy, which breaks it once a test copy is deleted.
   `macmon health` checks the installed service (one instance from its agent, the helper running
   from the place and answering); `--deep` also checks, once per helper version, that the helper
   does what this build asks of it (a short watch of itself with looks), for a deployment's verify. At most one macmon that isn't a test copy runs per user session,
   whatever started it (`Stats/SingleInstance.swift`; the installed copy wins, and the agent's over one started outside it); test copies
   (`--ui-testing`, XCTest's host) are exempt, and a check leaves none running
   (`Kit/provable/census.sh`). Test against the live helper with the signed build
   (`Tests/Helper.swift`).
6. **Private APIs are allowed but contained.** IOReport, the SMC, NetworkStatistics and the kernel
   `ledger()` call (`Kit/plugins/ProcessLedger.swift`: per-process CPU time, memory, graphics and
   Neural Engine memory for every process without root; prefer it over the helper) are used
   on purpose. Keep each behind one small wrapper, look symbols up at runtime where practical, and
   fail soft (hide the feature) when a symbol or channel is missing on a given macOS/chip.
7. **Keep the MIT notice.** `LICENSE` keeps Serhiy Mytrovtsiy's copyright line alongside ours, and the
   `NSHumanReadableCopyright` strings credit him, and `NOTICE` says what came from his Stats. Source
   files carry no per-file copyright headers.
8. **English only.** One `en.lproj`; don't add other localizations.
9. **Observe, never control, except keep-awake.** The app only reads system state. No writing
   SMC keys, no fan control, no changing power or hardware settings. The one exception is
   keep-awake (`Kit/plugins/KeepAwake.swift`, the only file allowed to do it): a mode the user
   turns on holds idle-sleep requests that macOS drops when the app exits, and the dark mode sets
   the built-in display's brightness to zero and restores it. Never a request that stops sleep on
   lid close or on Sleep, and no system setting changes. The second exception: copying each new
   screenshot to the clipboard when the user turns that on (`Kit/plugins/ScreenshotClipboard.swift`,
   the only file that writes the clipboard other than on a click). The provable check `invariants` searches
   the source for this and for invariants 1, 2 and 4 on every commit.
10. **Always-on means nearly free.** macmon runs all day, so its own CPU and energy cost is a
   feature. Budget: Release build at rest with the default widgets and no popup open stays under
   1% of one core, and the helper stays near zero when nothing calls it. The provable check
   `idle_cost` enforces `Kit/provable/budget` (instructions retired per second, the stable
   measure, plus CPU and wakeup ceilings). Any change to readers, widgets, timers or the helper
   is measured before and after with `macmon record` (the app binary's recorder:
   `macmon.app/Contents/MacOS/macmon record --name macmon --seconds 60`) and the numbers go in the
   commit message or FORK.md. Widgets redraw only when what they show changes. Expensive work (tracing, per-file I/O, deep scans) runs
   only on demand and is bounded in time. Prefer fewer wakeups: one shared timer, cache what only
   changes on events, no polling where a notification exists.

## Code direction

- Minimum deployment target is **macOS 27.2**, set once at the project level (no per-target
  overrides). Don't add `#available` checks or fallbacks for older systems.
- **Concurrency model.** Every target defaults to main-actor isolation
  (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, approachable concurrency, complete checking); the
  `smc` tool and the privileged helper default to `nonisolated`. UI and module code is main-actor. Anything
  that runs on a background queue is explicitly `nonisolated`: `Reader` and every reader subclass,
  the value types readers publish (which must be `Sendable`), `Repeater`, `DB`, `Store`,
  `Reachability`, `SMC`, `SystemKit`, and pure helpers. Readers sample in the background and
  `Reader.callback(_:)` delivers values to the module on the main actor, in order.
- `Kit`, every module and the privileged helper are in Swift 6 language mode (data races are errors), and the app builds
  with no warnings; keep it that way. Prefer `Mutex`/`Atomic` (Synchronization) over `@unchecked Sendable`; when
  `@unchecked` is unavoidable, say in a comment what makes it safe. Don't silence a module
  warning by restating `@unchecked Sendable` on a reader that has unprotected state.
- Logging is `os.Logger` via `debug`/`info`/`error` (subsystem = bundle ID). To watch it:
  `/usr/bin/log stream --level debug --predicate 'subsystem == "net.breatheoften.macstats"'`
  (use the full path: zsh has a `log` builtin).
- The project file uses Xcode's JSON format (`Stats.xcodeproj/project.xcproj`). Edit it with
  `/Applications/Xcode.app/Contents/Developer/usr/bin/xcodeproj` (targets, groups, settings) rather
  than by hand; that tool also needs to run outside Claude Code's sandbox.

- Persistence is `Kit/plugins/DB.swift`: one SQLite key/value table (system `libsqlite3`, WAL),
  JSON values. `insert` only updates memory and `flush()` writes at quit; pass `force: true` for
  data that must survive a crash (the Network totals are force-saved every 5 minutes). Use it (or a new table
  in the same database) rather than adding another storage dependency. No vendored binaries.

## Building and testing

`xcodebuild` does not work inside Claude Code's command sandbox ("Couldn't create workspace arena
folder"), and the NetworkStatistics framework is also blocked there; run those unsandboxed.

Build and test through **provable** (`flake.nix`, `Kit/provable/`), never with ad-hoc
`-derivedDataPath` folders:

```sh
nix run --inputs-from . provable#provable -- admit main       # HEAD: prove, judge, publish the channel (clean tree)
nix run --inputs-from . provable#provable -- prove            # toolchain, invariants, build, release, unit_tests
nix run --inputs-from . provable#provable -- prove idle_cost  # the at-rest measurement, only when named
nix run --inputs-from . provable#provable -- admit --only-judge main  # did this commit pass? Runs nothing (publishes when it did)
nix run --inputs-from . provable#provable -- update toolchain  # after an Xcode upgrade; commit it
# one-off xcodebuild in a check's slot (a single test, say); unrecorded:
nix run --inputs-from . provable#provable -- run build -- Kit/provable/xcodebuild.sh \
  test -scheme Stats -only-testing:Tests/GPUTests
```

`build` (Debug, signed, build-for-testing) keeps DerivedData in the `debug` cache slot
under `~/.cache/provable` (one capped folder; an edit rebuilds in about 5 s) and stores the
products as its outputs; `unit_tests` runs the Tests target against them; `release` builds the
Release app in the `release` slot.
Unchanged inputs reuse the earlier pass without running. The checks run the host's Xcode
(`host = true`: real HOME for signing), which the key can't see: `Kit/provable/toolchain` pins its
build and SDK, the `toolchain` check compares it with this Mac on every run (the others need it),
and `provable update toolchain` rewrites it; committing that moves the keys. `idle_cost` records
the Release app at rest with default settings and fails over `Kit/provable/budget` (invariant 10).
It measures only while nobody is at the Mac (display on, screen unlocked, no input for a minute
and none during the recording); otherwise it exits 75, "not now" (`notNow`), which is no failure.
So it is not part of admitting a commit, and it runs only when named (`on.named`: `provable prove
idle_cost`, with nobody at the Mac), never on a schedule: it is `exclusive`, so while it waits for the
machine every other provable step on the Mac waits too. Run it after a change to readers, widgets,
timers or the helper. New build state goes in a
slot or the outputs, never a new DerivedData folder elsewhere. Never run two `provable prove`s at
once in one checkout.

Tests are hosted in the app (`TEST_HOST` is the built `macmon.app`; the Xcode target and scheme
are still named `Stats`). The bundle ID is
`net.breatheoften.macstats` (helper `.SMC.Helper`, widgets `.Widgets`, app group
`$(DEVELOPMENT_TEAM).net.breatheoften.macstats.widgets`), so it no longer shares preferences with
the original Stats.

Signing is set once at the project level: `DEVELOPMENT_TEAM` (the maintainer's personal team,
`62TFP4YLS9`), automatic, "Apple Development"; that one setting is the only one to change to build
under another team. Don't add per-target signing overrides, and don't hardcode the team ID;
Info.plists use `$(DEVELOPMENT_TEAM)`.

UI tests (`UITests` target, in the same scheme) drive the real app through accessibility and need
automation mode (`sudo automationmodetool enable-automationmode-without-authentication`). They take
over the mouse, so only run them when the user says the Mac is free. The app's test flags:
`--ui-testing` (its own preferences suite, cleared at launch, a throwaway database, windows on the
non-main screen), `--keep-preferences` (keep the previous test run's preferences), `--show-setup`,
`--open-settings <page>` and `--no-preview`. Settings controls' accessibility identifiers are the
Store keys they write.

`Kit/scripts/install.sh` installs the `release` check's app (building it only if the sources
changed), replaces `/Applications/macmon.app` and relaunches it;
with Start at login on, login then always starts the latest install. The declarative path is
replacing it: provable publishes each admitted `release` on `refs/provable/channel/main`, the
Mac's home-manager config follows that channel, and provable's deployment installs it
(FORK.md, "Deployed from provable's channel"). To confirm the admitted build is in
`/Applications`: `provable-deploy-macmon status` (exit 0 when done) or `provable-deploy-macmon wait`.
The version is
`MARKETING_VERSION` at the project level (the widget extension inherits it).

Commit only when asked. `origin` is the GitHub repo `breathe/macmon`, the source of truth.
