# macmon

A macOS menu-bar system monitor (CPU, GPU, memory, disk, network, battery, sensors, Bluetooth,
clock).

It is derived from [Stats](https://github.com/exelban/stats) by Serhiy Mytrovtsiy (MIT License)
and developed independently with different goals:

- **Nothing phones home.** No updater, no cloud/remote monitoring, no telemetry, no public-IP
  lookup. The only automatic network traffic is the optional connectivity check, and only while
  something on screen uses it.
- **Light on battery.** Readers sample only what is visible, pause while the display sleeps or the
  screen is locked, and share one second-aligned timer.
- **Native data sources.** Kernel, IOKit and IOReport APIs instead of parsing command-line tools.

Requires macOS 27.2 or newer. English only.

## The privileged helper

Some data needs root: other users' and system processes' disk I/O and energy, per-process network
bytes (NetworkStatistics), and kernel tracing. macmon gets it from a helper bundled in the app
(`SMC/Helper`), a root launch daemon that the installed copy (`/Applications/macmon.app`)
registers through `SMAppService`; macOS asks you to allow it in System Settings → General → Login
Items & Extensions. The helper only answers callers signed with the same certificate as itself, and
every call it serves is read-only: it reads counters and the kernel's trace buffer, and never
changes a setting or writes an SMC key. Kernel tracing (the kernel's one trace buffer) runs only on
demand: a one-off file-activity trace lasts at most 30 s, and a watch (`macmon trace`, which
follows one process tree and writes what it opens to a file the caller passed) lasts only while
its caller holds it, at most an hour without renewal; either way tracing is switched off and the
buffer freed when it ends.

## Building

```sh
xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Debug \
  -derivedDataPath /tmp/stats-dd build
```

The app and its helper must be signed by your own Apple team:
signing is automatic and set once, by the project-level `DEVELOPMENT_TEAM`. Change that one
setting, or pass `DEVELOPMENT_TEAM=<your team ID>` to `xcodebuild`. The helper checks that its
caller is signed with its own certificate, so the app and helper must be signed together.

See [FORK.md](FORK.md) for what changed from upstream and the roadmap, and [CLAUDE.md](CLAUDE.md)
for the rules the code follows.

## License

MIT — see [LICENSE](LICENSE) and [NOTICE](NOTICE). Copyright © 2026 The macmon Developers;
portions copyright © 2019 Serhiy Mytrovtsiy.
