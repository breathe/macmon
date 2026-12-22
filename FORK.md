# Project notes

This app started as [exelban/stats](https://github.com/exelban/stats) (MIT, © 2019 Serhiy
Mytrovtsiy) at upstream `v3.1.1` + three popup redesign commits (`064445c8`). It is now developed
as its own app on branch `main`, in the repo `breathe/macmon`; it no longer tracks
the original. The rules to preserve are in
[CLAUDE.md](CLAUDE.md).

## Removed

| Removed | Why | Where it was |
|---|---|---|
| App updater | Checked `api.mac-stats.com` / GitHub on launch and silently downloaded + installed new builds | `Kit/plugins/Updater.swift`, `Stats/Views/Update.swift`, update UI in `AppSettings.swift` / `Setup.swift`, scheduling in `Stats/helpers.swift`, `AppDelegate.swift` |
| System Stats cloud ("Remote") | Account login, device registration, metric upload over MQTT, remote commands | `Kit/plugins/SystemStats.swift`, `Modules/Remote/` (whole target), `Kit/scripts/install.sh`, call sites in `Kit/module/reader.swift`, `Kit/module/popup.swift`, `Modules/Sensors/readers.swift`, `AppSettings.swift`, `AppDelegate.swift` |
| Donation prompts | Monthly "support the app" window, donate buttons in Settings and Setup, "Report a bug" link, all pointing at the original author | `Stats/Views/Support.swift`, `Settings.swift`, `Setup.swift`, scheduling in `Stats/helpers.swift`, `Assets.xcassets/support` |
| Translations | English only | 40 `*.lproj` folders, stale `en.xcloc` export |
| Upstream repo metadata | Funding links and issue templates for the original repo | `.github/FUNDING.yml`, `.github/ISSUE_TEMPLATE/`, `.github/workflows/issue-template.yaml` |
| LevelDB | Prebuilt, unpinned C++ binary (`libleveldb.a` + Snappy) used as a key/value store; replaced by the system SQLite (`Kit/plugins/DB.swift`, `~/Library/Application Support/net.breatheoften.macstats/macstats.sqlite`). The unused 24 h history store went with it | `Kit/lldb/`, `Kit/scripts/build-leveldb.py`, Makefile `leveldb` target |
| Upstream tooling | Scripts for upstream's releases and translations, three of which were copied into `Kit.framework` | `Kit/scripts/{SMJobBlessUtil,changelog,i18n}.py`, `Kit/scripts/updater.sh`, `.github/workflows/{release,i18n}.yaml` |
| Upstream CI | GitHub Actions build and SwiftLint on macOS runners; provable's checks, run on the developer's Mac, replace them | `.github/workflows/{build,linter}.yaml` |
| Public IP lookup | `curl https://ip.mac-stats.com` on launch and every network change (IP + country to the author's server), plus refresh scheduler, popup/dashboard/preview rows, "public IP changed" notification, `$addr.public*`/`$addr.countryCode`/`$addr.flag` text-widget tokens, and the emoji/country-code option. The desktop widget and the text widget default now show the local IP | `Modules/Net/*` |
| Make | Upstream's release pipeline (Developer ID export, notarization with the author's keychain profile, `create-dmg` cloned at build time, version bump); CI runs the SMC tests script directly | `Makefile`, `SMC/Makefile`, `exportOptions.plist` |
| Intel support | macOS 27 is Apple-silicon-only. `ARCHS = arm64` project-wide; dangling `IntelPowerGadget.framework` reference removed | project file |
| Clock NTP sync | Optional UDP query to `pool.ntp.org`; redundant with macOS time sync | `Modules/Clock/reader.swift`, `Modules/Clock/settings.swift` |

`RemoteType` (still adopted by module value types) moved to `Kit/types.swift`; the `Version` struct
used by `isNewestVersion` moved to `Kit/helpers.swift`.

## Efficiency changes

| Change | Where |
|---|---|
| Network connectivity ping runs only while something uses it: popup/settings open, Dot widget or a `$icmp` text widget in the menu bar, or connection notifications on (reader sleep mode) | `Modules/Net/main.swift` (`updateConnectivityDemand`) |
| All readers pause while the display sleeps, the screen is locked or the user session is switched out, and resume after; the state is also read at launch, so an app started while locked stays paused (it ran at full cost before: 47-81 M instructions/s, now 0.02) | `Kit/module/module.swift` (`observeIdleState`) |
| One shared 1 Hz timer, aligned to wall-clock seconds, drives every reader instead of one timer per reader; it is cancelled when nothing is running | `Kit/plugins/Repeater.swift` |
| Sampling slows 2x in Low Power Mode or under serious thermal pressure, 4x when critical (the clock keeps its pace) | `Kit/plugins/Repeater.swift` (`slowdown`) |
| CPU load and network speed are read every 2 s at rest (Update interval setting; 1 s still a choice) and every second while that module's popup or settings are open (`fastWhileViewed`); the network speed is per second whatever the interval. At rest, Dec 10, 2026: 29-35 M instructions/s, 0.8-1.2% CPU, 3.6-4.7 wakeups/s against 47-51 M, 1.4-1.5% and 5.9-7.5 | `Kit/module/reader.swift`, `Modules/CPU/readers.swift`, `Modules/Net/readers.swift` |

## Done since the fork

- **Privileged helper is required** (root launchd daemon via `SMAppService`, installed in first-run
  setup, checked at every launch). Read-only calls: `processStats` (CPU time, memory footprint,
  disk I/O, energy for every process) and `networkStats` (per-process bytes via NetworkStatistics). Only our app, signed by team
  `62TFP4YLS9`, can connect. `SMJobBless` and the helper's file-deleting uninstall call are gone.
- **No more parsing command-line tools:** `ps`, `top`, `nettop`, `uptime`, `pmset`,
  `curl` are gone from the sampling paths. Process lists include system processes: CPU, RAM and
  GPU from the kernel ledger (no root), Disk, Battery and Network from the helper.
- **GPU:** reads only `PerformanceStatistics`; adds power (W), clocks and residency, throttling,
  power target, per-process GPU memory. On this M5 Max the millijoule IOReport channels (CPU, ANE,
  DRAM energy) stay at 0 for an unprivileged process; ANE power shows only if its channel moves.
- **Swift 6:** main-actor default isolation everywhere; `Kit` and every module in Swift 6 mode,
  with no concurrency warnings left.
- **SwiftUI popups** for every module on a shared toolkit
  (`Kit/module/PopupKit.swift`). Rate charts (Disk, Network) scale to their peak and show it
  instead of a percent axis. The Network popup dropped the old chart settings (history length,
  scale, reverse order) and the "interface details" toggle; all details always show.
- **Network readers:** the connectivity check is one blocking ICMP echo (or HTTP HEAD) per tick on
  the reader's queue, instead of a main-run-loop socket plus a private timeout timer. The usage
  reader's state sits behind one lock. That fixed a bug where a Wi-Fi location-permission change
  published raw interface byte counters as a rate (a one-off multi-GB/s spike).
- **Fan control removed:** the app only reads fan speeds. Gone: the Sensors popup's fan modes and
  speed slider, the "save fan speed" and "synchronize fans" settings, the SMC write path, the
  `smc` tool's `set`/`fan`/`reset` commands, the helper's fan calls and its use of the `smc`
  tool (the helper is now strictly read-only, version 1.6.0), and the Python-driven fake-IOKit
  SMC test suite (`Tests/SMC.swift`, `Kit/scripts/run-smc-tests.py`). The app no longer bundles
  the `smc` tool.
- **Sensors:** SwiftUI popup (fans, then one section per sensor type; click a sensor for its
  history) and Swift 6; reader state behind one lock; `Sensors_List` is a value type.
- **Battery:** power-source changes arrive via `notify_register_dispatch` on the reader's queue
  instead of a run-loop source that read IOKit on the main thread.
- **Disk:** activity caches the volume → driver mapping instead of rebuilding a DiskArbitration
  session every tick; capacity is read every 10 s by default.
- **Storage** writes only at quit (plus network totals every 5 min); popup-only readers don't save
  or replay values.
- **Per-process GPU memory from the kernel ledger:** the private `ledger()` call reads each
  process's `graphics_footprint` (plus its compressed part) directly, for every process without
  root, and matches what `footprint` reports. It replaced the helper's `footprint` spawn (helper
  1.7.0 has no `gpuMemory` call), so nothing spawns a tool for data at all.
- **CPU and RAM process lists from the ledger:** CPU time and memory footprint come from the
  ledger for every process, no helper round-trip (CPU time matches rusage within a few percent;
  the ledger's `cpu_time` is labelled ns but counts mach ticks). The ledger's energy is "billed"
  energy, much smaller than rusage's task energy, so the Battery list stays on the helper, as does
  Disk (the ledger has no read counter).
- **Neural Engine memory per process** (GPU popup, while any process holds some), from the
  ledger's `neural_footprint`; a full scan of ~1,500 processes takes ~20 ms.
- **SwiftUI everywhere a person looks:** every popup, settings page (module, widget, popup and
  notification tabs, app settings, the module page and sidebar), the first-run setup, the dashboard
  page, the settings-window previews and the dashboard tiles are SwiftUI, on `PopupKit`,
  `SettingsKit` and `PreviewKit`. The settings window keeps its AppKit split view and toolbar.
  About 1,700 lines of the old AppKit view helpers are deleted. Drag-to-reorder strips (widgets,
  combined modules, Stack widget, Clock order) became lists with move buttons or context menus.
- **Own identity:** the app is **macmon** (`macmon.app`; bundle ID unchanged) with its own icon,
  an eye whose pupil is a bar and line chart (`Stats/Supporting Files/macmon.icon`, which also
  generates the menu bar icon). The Xcode project, scheme and source folders are still named
  `Stats`.
- **Modernized for the macOS 27.2 minimum:** no `#available` checks, no Intel code paths
  (`arch(x86_64)` branches, the Intel platform and its SMC sensors), launch at login via
  `SMAppService.mainApp` only (the `LaunchAtLogin` helper app is gone). The app builds with no
  warnings.
- **Startup hardware info** (model, GPU, memory, startup disk) comes from sysctl, the IORegistry
  and URL resource values instead of `system_profiler` and `diskutil`; nothing spawns a tool to
  read data any more.
- **Clock:** the day offset shown for clocks in other time zones was always 0 (it compared
  day-of-era ordinals, which restart at midnight in each zone); fixed in the popup and dashboard.
- **Removed** the "Successfully updated" notification and its version comparison (an updater
  leftover; it was the source of the long-failing `testIsNewestVersion_beta`).
- **Bluetooth:** no `system_profiler`; batteries come from the HID registry, the accessory power
  sources and the BLE battery service (scanned in bursts). IOBluetooth and CoreBluetooth are used
  only once the Bluetooth permission is granted (without it, `pairedDevices()` blocks forever),
  and never on the main thread. All reader state lives on one queue, where CoreBluetooth calls
  back. Without the permission, a device seen by two sources can show twice (they're matched up
  via the paired-device list).
- **Settings windows:** pages hosted in SwiftUI fill the window (`sizingOptions = []`); before,
  a hosted page's ideal size capped the window and some opened a few points tall. A saved frame
  smaller than the minimum is ignored, and centring uses the screen's visible frame.
- **UI tests** (`UITests`): click through the sidebar, every module tab, a picker, a notification
  threshold, the widget strip, an app setting and Setup's presets, and check each setting survives
  a relaunch. The app runs them on its own preferences and database (`--ui-testing`) and on the
  second screen when there is one.
- **`Kit/scripts/install.sh`** builds Release into `/Applications` and relaunches, so the login
  item always starts the latest build. The widget extension now inherits the app's version (a
  leftover build phase read it from the old `project.pbxproj` and left it at 3.1.1).
- **Deployed from provable's channel** (Nov 2026): when `gate main` admits a commit,
  provable publishes the `release` outputs on `refs/provable/channel/main` (a generated flake
  pinning their store path and hash). The Mac's home-manager config (`~/software/nixos-home`,
  provable's `homeManagerModules.follow` and `modules/home-manager/macmon.nix`) follows it:
  `provable-follow-macmon` moves the input, commits the lock and switches, and the switch hands
  the new build to provable's deployment `provable-deploy-macmon`, which installs
  `/Applications/macmon.app` (nothing to do when it's already that build) and retries each
  minute while keep-awake is on. `provable-deploy-macmon status` (JSON), `… wait` and a plain
  run (converge now) let you confirm or drive it; log `~/Library/Logs/provable-deploy-macmon.log`.
  A launch agent starts the app at login and after a crash; the
  app then shows "Start at login: by launch agent ..." and drops its own login item
  (`LaunchAtLogin.agent`, `MACMON_LAUNCH_AGENT`). SIGTERM now quits like Quit, saving the database.
  Since Dec 2026 the channel lives on GitHub (`breathe/macmon`; the gate pushes it before
  the local ref moves, `channelRemote`) and is signed as provable's own: each channel commit by a
  key this Mac's Secure Enclave holds, and co-signed (`channel.sig`) by a post-quantum ML-DSA-65
  key it also holds (`Kit/provable/channel-keys.nix`; routes `macmon-channel`,
  `macmon-channel-pq`). The follower requires both (`signedBy`). `provable admit main` checks,
  gates and publishes HEAD in one step.

- **Network reader:** the primary interface (several configd round trips, more with VPN
  interfaces) was looked up several times a tick; it is now cached until the network path changes
  (`Reachability.generation`). The interface scan runs once a tick, and the Wi-Fi link rate (an XPC
  call to airportd) is read once instead of once per address. Release build at rest with the
  default widgets: 1.45% → 0.7% of a core.
- **Per-file I/O tracing** (helper 1.8.0, `traceFileIO`): a bounded kdebug trace, the kernel
  tracing `fs_usage` uses, which works with SIP on. For up to 30 s the helper collects file-system
  and system-call events and sums them per process and file: bytes read/written by system calls
  (page-cache hits included) and block I/O that reached the disk, with time spent in each. It
  returns "busy" if another tool holds the trace buffer in the foreground, borrows tailspin's
  background buffer and hands it back, and always switches tracing off (also on SIGTERM; the
  helper doesn't exit mid-trace). 3 s on a busy machine: ~1.1M events, 0.1–0.3 s of helper CPU, no
  events lost with a 64 MiB buffer (16 MiB dropped some). Disk writes for files opened before the
  trace can't be named. Nothing in the app uses it yet; it is the base for the recorder.
- **Helper in Swift 6** language mode (the `smc` tool is still Swift 5).
- **`macmon record`** (`Stats/Recorder.swift`): a headless mode of the app binary that records
  named processes (and with `--tree` their descendants) over time: CPU time and memory from the
  ledger, wakeups, energy, disk bytes, instructions and cycles from rusage, and with `--io` the
  helper's per-file trace. It records whether the display slept or the screen locked, since
  macmon pauses then. It runs as the app, so the helper accepts it.
- **Cost at rest, measured with it (Nov 25, 2026).** The installed app with the user's settings
  (GPU on) plus helper went from 4.4% of a core to 1.6%:
  - The GPU module took an IOReport sample (energy model, clocks, frame rate) every second for
    values only the popup, dashboard or a `$power`/`$frequency`/`$fps` text widget shows; it now
    takes it only then (`Module.viewsVisible`): 2.5% → 1.4% with GPU on.
  - The helper's NetworkStatistics monitor, once started by a popup, followed every connection
    on the system forever (0.9%, 32 MB); it now stops after a minute without a request (helper
    1.9.0): 0.01%, 6 MB.
  - Mini and Speed widgets redrew on every reading; most of the remaining cost was Core
    Animation commits. They now redraw only when the shown text or color changes: defaults 54 →
    39 M instructions/s, about 1.35% → 0.9% CPU.
- **Tighter menu bar.** Percentage widgets fit their label and a two-digit value in fixed-width
  digits (growing only at 100%) instead of a fixed 31-36 pt; speed rows are 44 pt (the widest
  rate is 43); the speed widget shows no activity dots by default. With combined modules (one
  menu-bar item, 4 pt apart) the default set went from about 410 to 330 pt.
- **`idle_cost` provable check:** the Release app with default settings, recorded at rest for
  60 s against `Kit/provable/budget` (48 M instructions/s, 1.5% CPU, 10 wakeups/s). The
  `toolchain` check now uses provable's generated-content support (`provable update toolchain`),
  checks run in provable's host mode (no environment setup in the scripts), and the test check
  gets a writable copy of the build from provable (`copies`). It quits the installed macmon for
  the measurement (reopening it after), saves a menu-bar screenshot with the recording, and
  rejects a run in which the test copy had a window or popup open.
- **Keep-awake** (`Kit/plugins/KeepAwake.swift`, menu in `Kit/module/KeepAwakeMenu.swift`): a cup
  in every popup's header opens three modes, for 1 to 8 hours or until turned off: keep the screen
  on and unlocked (idle display sleep only; a screen saver, if one is set, still starts), keep the
  Mac running while the screen can turn off (idle system sleep only), and keep unlocked with the
  screen dark (the built-in display at brightness 0 after 30 s without input: backlight off,
  windows still drawn, screenshots work; brightness keys light it, turning off restores it, and a
  crash restores it at the next launch). A cup shows in the menu bar only while a mode is on, full
  when the mode keeps the screen on and empty when the screen can turn off (on 17 Dec 2026 "Keep
  the Mac awake" was on through a video call on battery and the display still went off three
  times, which looked like sleep; hence the name, the order and the two cups). Every 10 s the app
  checks macOS still has its request, and asks again or turns the mode off. Optional stop below
  20% battery. `macmon keep-awake [--system|--screen|--dark] [--for 2h] [-- command]` holds a mode
  from the command line, like `caffeinate`. Lid close, Sleep, and low-battery and thermal sleep
  still happen; macOS drops the requests when the process exits. Quit turns a mode off; a stop by
  SIGTERM (the deployment replacing the app) keeps it, and a launch within 10 minutes puts it back
  with what was left of its time (Dec 2026), so keep-awake no longer holds up an install: the
  deployment's `macmon-may-stop` holds the Mac awake across the gap (`caffeinate -i`, 5 minutes)
  and only `macmon keep-awake` and `macmon record` still make it wait. Invariant 9 names it as the
  one exception, and the confined provable check `invariants` searches the source on every commit:
  power requests and brightness only in that file, nothing that stops lid-close sleep or changes
  power settings, no SMC writes, processes spawned only to relaunch or run keep-awake's command,
  outbound connections only in the Network module's check.
- **Copy new screenshots to the clipboard** (`Kit/plugins/ScreenshotClipboard.swift`, General
  settings' Screenshots section: the toggle, the folder watched, a warning with a link to Privacy
  settings when macmon may not read it, and the last copy's time and delay; preference
  `ScreenshotClipboard`, off by default): replaces a Folder Action that took
  seconds. macOS reports changes to the screenshot folder (its own setting, followed if it moves)
  through FSEvents with no latency, so nothing runs between screenshots. A file is copied once,
  when macOS marked it a screen capture (`kMDItemIsScreenCapture`), it is under 15 s old and its
  image is complete. The clipboard gets the file's bytes as they are (PNG) and a TIFF made only if
  a paste asks for one. 9 ms from the file landing to the clipboard in the tests. The second
  exception in invariant 9; `invariants` allows the clipboard to be written only there and by a
  click (the Clock popup's dates). The setting is followed live, so `defaults write` or a
  declarative configuration turns it on without a relaunch.
- **Service lifecycle** (Dec 2026): copies of the app other than `/Applications/macmon.app` (test
  hosts, measurement copies, Debug builds) never ask macOS about registrations. Asking
  `SMAppService` for the helper's status moves macOS's record of the helper's parent app to the copy
  that asks (seen with `sfltool dumpbtm`); a unit-test copy did, provable deleted it after the run,
  and launchd couldn't start the helper for three hours (EX_CONFIG), while helper calls without a
  time limit hung the next test run. Now every helper call has a time limit (2 s for a version, 5 s
  for process and network stats, the trace's length plus 10 s), helper tests skip quickly when it
  doesn't answer, the installed copy registers the helper again when it is enabled but doesn't
  answer twice 3 s apart, and the `invariants` check allows `SMAppService` only in
  `Kit/helpers.swift` and `macmon health`. `macmon health [--json] [--within S]` is the health
  command provable's service model (provable `proofs/service.lean`, `borrows`) runs before and
  after a check borrows the service: one macmon, from the place, started by launchd; the helper
  enabled, run from inside the place, answering at the installed version.
- **provable's observer: `macmon trace`** (helper 1.10.0, Dec 2026): `macmon trace --root PID
  --out FILE` (also `macmon --root PID --out FILE`, the form `provable prove --observer PROGRAM`
  starts) asks the helper to `watch` a process and everything descended from it, and writes what
  they do as JSON lines in provable's observer format (fork, exec, exit, open with mode, failed
  opens, `resolved: false`, lost, expiring, and a last `observed` line with why it ended).
  Standard input is the lease: `{"renew":true}` lines move the hour-long backstop on, EOF ends it;
  the helper also ends it when the caller's connection closes. Measured before building it (a
  standalone root tool during a looping cold build): the kernel reports lookup paths whole (375
  bytes and more; the expected ~184-byte limit isn't there), open flags sit in argument 2 (open) or
  3 (openat), dropping disk events saves nothing (0.2% of events), the kernel's per-process filter
  doesn't follow children (so the helper reads every event and drops other processes'), and
  16 MiB loses events where 64 MiB doesn't. What the trace taught: paths come from the kernel's
  lookups, never from asking for a descriptor's path afterwards (by then it may be closed and
  reused for another file); after a symbolic link the kernel goes on with the link's target, so
  `/etc/...` arrives as `private/etc/...`. That remainder is all the kernel reports of such an
  open (the lookup that ended at the link isn't reported, and `fs_usage` shows the same), so a
  relative lookup is either the path as passed or what followed a link, and nothing says which.
  It is joined with the call's folder only when the disk agrees (the file is there, or for a
  failed open its folder is there without it, and no part between is a link); otherwise it is
  written as the kernel gave it with `resolved: false`, unless the still-open descriptor ends
  with exactly that remainder. Before this a failed open through a link was written, as resolved,
  at a path that was never looked at. Working
  directories are followed from the trace (inherited at fork, `chdir`, re-read at exec, uncertain
  after a `posix_spawn` that may set one); and the kernel's "exit" also fires right after every
  exec, so an exit counts only if the process is gone or a zombie 50 ms later (2 ms until helper
  1.12.1: on a busy machine a short-lived process was now and then ended before its last opens,
  read late from another CPU, and they were dropped). Observed
  `provable prove` of build and unit_tests: no events lost, never behind, about 1.2 M kernel
  events/s machine-wide and 10–18% of a core in the helper while a run is observed (nothing when
  none is); about a sixth of opens unresolved (8,022 of 48,077), two thirds of them remainders
  after a framework's `Versions/Current` link (`A/Resources/Info.plist`) closed before the
  helper could ask, the rest mostly failed relative opens (`@rpath/…`) whose folder isn't there.
  Processes the system starts for a run aren't its descendants (the unit tests' host app is
  launchd's child, and neither LaunchServices nor the kernel records who asked for it), so
  `--under DIR` (helper 1.11.0, any number) names folders whose programs are followed however
  they were started, with the services the system holds such a program responsible for (its XPC
  services); each arrives as a `fork` line with `adopted` saying why, and the first line says who
  is followed (`follows`, `under`). With the run's temporary folder named, an observed unit_tests
  run follows the test host (648 opens) and its one XPC service (53). A program is recognised when
  the helper reads its start (about 10 ms later, more when busy): one that has already ended by
  then is missed. `--looks` (helper 1.12.0) adds a `look` line for each file asked about and not
  opened (stat, lstat, access, getattrlist, readlink and their `*at` forms), with `ok` and
  `resolved` as an open has them: provable takes a step's read set from the observer, and a build
  that is up to date opens none of its sources, it only stats them. Looks cost the kernel trace
  nothing (the watch already reads every system call and lookup machine-wide, and dropped these);
  what they add is lines, so each process writes a look once for the same path and outcome
  (`"dedupes":["look"]` on the first line), never across processes (each belongs to one step).
  Off unless asked.
  `macmon health --deep` checks the installed helper itself, since the deployed Release app has
  no tests (a helper change is admitted with its watch tests skipped against the older helper,
  until the deployment installs it): a one-second watch of its own process with looks, against
  what this build's helper writes. It starts a kernel trace, so it runs once per helper version
  (the version and time it last passed are kept as `health_deepPassed`) and otherwise says when
  it passed; `--deep-now` runs it regardless; kernel tracing in use means "not now", no failure.
  For the deployment's verify.
- **provable module** (`Modules/Provable`, Dec 2026): a menu-bar dot for the level provable gives
  everything it runs on this Mac (green ok, orange attention, red failing; also a text widget, the
  icon or a label) and a popup with, per repository, the newest admitted commit of each target and
  whether this Mac's deployment has installed it (or is waiting, and why), what is not ok (with why, since when, and a
  link that shows the step's record in the Finder), the checks that run of themselves (their
  summary, last pass and next look), held takes, the runs going on, and who holds the machine.
  provable owns the meaning: the module only decodes `provable.status` (v2), the document provable
  rewrites at `~/.cache/provable/status.json` (by rename, so the reader watches the folder) after
  each run, take, gate and `due` look. No timer and no tool started (invariants 3, 4, 10): it reads
  once at start and then only when the file changed, and pauses while the Mac is idle. Shown only
  where provable has run (its cache folder exists). Measured at rest with it on by default
  (`idle_cost`, Dec 9, 2026): 42.4 M instructions/s, 1.11% CPU, 8.4 wakeups/s, against 45.5 M,
  1.02% and 7.6 before it, all within the budget; the difference is within the run-to-run spread.
- **One macmon per session** (Dec 2026): three times on Dec 10 a second `/Applications` copy ran
  beside the agent's, each started at the moment MenuBarAgent logged "Asked to bootstrap a new
  process with identity app<application.net.breatheoften.macstats…>": a test copy of the exact
  installed build (idle_cost's, a measurement's) had just quit, and macOS relaunched "the app"
  from /Applications to rehost its status items. At launch, a copy that isn't a test copy now
  exits when another non-test copy runs, unless it is the installed one and the other isn't, or
  the agent started it (then the other is stopped with SIGTERM, which keeps its keep-awake mode):
  on Dec 22 such a relaunch came just before the agent's start, and the agent's copy left. Test
  copies (`--ui-testing`, or hosting XCTest) are told apart by their arguments and environment
  (KERN_PROCARGS2). idle_cost and view_cost end with a census (`census.sh`): more than one
  non-test copy, or a test copy left, fails the step with each pid, start and arguments; `macmon
  health` names them the same way. Health counts only copies that aren't test copies, and lists
  test copies apart (`test_copies` in `--json`): a deployment's health check, run while
  idle_cost's or view_cost's test copy is up, would otherwise fail and roll the build back.
- **`view_cost`: what an open detail view costs** (Dec 2026, provable family check, run only when
  named: `provable prove view_cost`, or one view as `view_cost.popup_CPU`): one step per view that
  `views` lists (each module's popup, pinned open by the test-only `--open-popup <Module>` flag;
  each module's settings page with its preview; the Dashboard page; the combined popup), measured
  as idle_cost measures the app at rest, with the same "not now" rules. Both borrow the installed
  macmon stopped (`borrows`, Dec 22, 2026: the user's decision; it ran beside the test copy
  before): provable starts it again after each reading, and a reading during which another macmon
  ran fails. Budgets are in `Kit/provable/view_budget`, one line per view and measure, set after
  at least 3 readings; a view with no line is only reported. First reading, Dec 11, 2026: the CPU
  popup open, 460 M instructions/s, 12.4% CPU, 24.8 wakeups/s, 261 MB. Budgets set Dec 22, 2026
  from three rounds: dearest are the CPU popup (366 M/s, 12.6%) and settings page (386), the
  Sensors popup (366) and the GPU settings page (314); at rest the app reads 29-33 M/s and
  1.1-1.2% alone, against 41-53 in earlier readings beside the installed copy.
- **`idle_cost` measures only while nobody is at the Mac** (Dec 2026): the display on, the screen
  unlocked, no keyboard or mouse input for a minute and none during the recording; otherwise it
  exits 75 ("not now", provable's `notNow`), which is no failure. With someone at the Mac the
  reading was 49.6–51.9 M instructions/s against 45.5 at rest, since what they do changes what
  macmon redraws. It ran of itself hourly (`on.every`, provable's `due`) until Dec 16, 2026, when a
  scheduled run waiting for the machine behind another project's 20-minute download held every
  other step on the Mac with it; it now runs only when named (`on.named`), not when a commit is
  admitted, and `exclusive = true` (provable's `quiet` until Dec 2026) keeps every other provable step on the machine out while it
  measures. Its one-line `summary` (the reading, or why there is none) shows in
  `provable status` and the provable module. It launches the test copy with `open`, not as its
  own child: `due` runs from a launch agent with `ProcessType` Background, and a child inherits
  that throttling, which read as 1.5–1.9% CPU and 11–13 wakeups/s for the same build that
  measured 0.6–1.2% and 6–9 launched normally (Dec 9, 2026); the installed app runs interactive.
  Each reading, pass or fail, is also sent as provable measure events
  (`million_instructions_per_second`, `cpu_percent`, `wakeups_per_second`), so a commit's
  `Measure: <name> down` claim is judged from the readings at its parent and at it.
- **Built and tested through provable** (`flake.nix`, `Kit/provable/`): host-process checks that
  run `/usr/bin/xcodebuild`. `build` (Debug, signed, 20 s clean, about 5 s after a one-file edit)
  keeps DerivedData in the `debug` slot (560 MB) and stores the products (45 MB) as its
  outputs; `unit_tests` runs the hosted tests on a writable copy (77 tests, 17 s). Unchanged
  inputs reuse the pass in 0 s. The checks restore the real `HOME` (automatic signing finds the
  login keychain through it, and Xcode's per-user caches stay shared) and pin the host Xcode in
  `Kit/provable/toolchain`, since provable's keys can't see the host. A signed app stored with
  `nix store add` still verifies and launches. One build folder per configuration: `install.sh`
  installs the `release` check's output (its `release` slot replaced
  `macmon-install.noindex`), and one-off xcodebuild runs go through a check's slot
  (`Kit/provable/xcodebuild.sh`) instead of `/tmp/stats-dd`.

## Investigated and set aside

- **DTrace** (Nov 2026): the helper can drive `libdtrace` (a public SDK library) with built-in,
  allowlisted D programs, but on macOS 27 with SIP on there are no kernel providers at all
  (`syscall`, `io`, `sched`, `proc`, `vminfo`, `profile`, `fbt`: "does not match any probes"), only
  user-space USDT probes in unprotected processes. It would need `csrutil enable --without dtrace`.
  The working experiment is on branch `ben/dtrace-experiment`. The kernel ledger and the helper's
  rusage/NetworkStatistics calls cover most of what it would have added. Disk I/O per file now
  comes from kdebug instead (above); scheduler latency is still out of reach.

## Roadmap

- **UI tests:** the shortcut recorder is still unchecked by them, and a run stopped partway can
  launch the installed app (same bundle ID).
- **GPU module at rest** still costs about 7 M instructions/s for its per-second utilization read.
- **Recorder in the app:** a debugging view built on `macmon record` and `traceFileIO`.
- **DTrace**, only if SIP's DTrace restriction is ever relaxed (`ben/dtrace-experiment`).

## Verifying no phone-home

Build, then scan the binaries for hosts:

```sh
nix run --inputs-from . provable#provable -- prove release
find ~/.cache/provable/release-no_shell-*/cache/DERIVED/Build/Products/Release/macmon.app \
  -type f -perm +111 -print0 | xargs -0 strings | grep -oE "https?://[^ \"]+" | sort -u
```

Expected: no `api.mac-stats.com`, `api.github.com`, `*.system-stats.com`, and no
`Remote.framework` in `Contents/Frameworks`. Remaining URLs should only be links opened in the
browser on click (two help links) and `google.com`, the default target if the user switches the
connectivity check to HTTP mode.
