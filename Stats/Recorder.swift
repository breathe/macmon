import Foundation
import Synchronization
import CoreGraphics
import IOKit.ps
import Kit

// `macmon record`: a headless mode of the app binary that records processes' resource use over
// time and prints (or writes) one JSON document. It runs as the app, so the privileged helper
// accepts it; it starts no UI, no modules and no timers of the app's.
//
//   macmon.app/Contents/MacOS/macmon record --name macmon --seconds 60 --out recording.json
//
// Per process and interval: CPU time and memory footprint from the kernel ledger (any process,
// no root), wakeups, energy and disk bytes from rusage (this user's processes; others through the
// helper, which has no wakeups). With --io, the first up-to-30 s also run the helper's kernel
// file-I/O trace. The machine facts that change what a recording means (display asleep, screen
// locked, on battery, Low Power Mode) are recorded at start and end: macmon pauses its sampling
// while the display sleeps, so a recording of it then measures nothing.
nonisolated enum Recorder {
    struct Options {
        var pids: [Int32] = []
        var names: [String] = []
        var tree = false
        var seconds = 60.0
        var interval = 1.0
        var io = false
        var out: String?
    }

    struct Recording: Codable {
        var format = "macmon.recording.v1"
        let started: Date
        let seconds: Double
        let interval: Double
        let host: Host
        let hostAtEnd: Host
        var processes: [Process]
        var totals: Summary
        var fileIO: FileIOTrace?
    }

    struct Host: Codable {
        let model: String
        let macOS: String
        let displayAsleep: Bool
        let screenLocked: Bool
        let onBattery: Bool
        let lowPowerMode: Bool
    }

    struct Process: Codable {
        let pid: Int32
        let name: String
        var samples: [Sample] = []
        var summary: Summary?
    }

    struct Sample: Codable {
        let t: Double            // seconds since the recording started
        let cpuTime: UInt64      // ns, cumulative
        let footprint: UInt64    // bytes
        let wakeups: UInt64?     // interrupt + package-idle wakeups, cumulative
        let energy: UInt64?      // nJ, cumulative
        let diskRead: UInt64?    // bytes, cumulative
        let diskWritten: UInt64? // bytes, cumulative
        let instructions: UInt64? // retired, cumulative: unlike CPU time, the same on any core or clock
        let cycles: UInt64?       // cumulative
        let windows: Int          // on-screen windows the process owns, menu-bar items aside:
                                  // more than 0 means a popup or window was open, so not at rest
    }

    struct Summary: Codable {
        var seconds: Double = 0
        var cpuPercent: Double = 0       // of one core, averaged over the recording
        var peakCPUPercent: Double = 0   // highest single interval
        var wakeupsPerSecond: Double?
        var watts: Double?
        var footprintMax: UInt64 = 0
        var diskReadBytes: UInt64?
        var diskWrittenBytes: UInt64?
        var millionInstructionsPerSecond: Double?
        var millionCyclesPerSecond: Double?
    }

    static func run(_ arguments: [String]) -> Int32 {
        var options = Options()
        var args = arguments[...]
        func value() -> String? { args.popFirst() }
        while let arg = args.popFirst() {
            switch arg {
            case "--pid": guard let v = value(), let pid = Int32(v) else { return usage("--pid needs a process ID") }; options.pids.append(pid)
            case "--name": guard let v = value() else { return usage("--name needs a process name") }; options.names.append(v)
            case "--tree": options.tree = true
            case "--seconds": guard let v = value().flatMap(Double.init), v > 0, v <= 3600 else { return usage("--seconds is 0–3600") }; options.seconds = v
            case "--interval": guard let v = value().flatMap(Double.init), v >= 0.1 else { return usage("--interval is at least 0.1") }; options.interval = v
            case "--io": options.io = true
            case "--out": guard let v = value() else { return usage("--out needs a file") }; options.out = v
            case "-h", "--help": return usage(nil)
            default: return usage("unknown argument \(arg)")
            }
        }
        guard !options.pids.isEmpty || !options.names.isEmpty else { return usage("name at least one --pid or --name") }

        let recording = record(options)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(recording) else { return fail("could not encode the recording") }
        if let out = options.out {
            do { try data.write(to: URL(fileURLWithPath: out)) } catch { return fail("could not write \(out): \(error.localizedDescription)") }
            FileHandle.standardError.write(Data(summaryLine(recording).utf8))
        } else {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        return 0
    }

    // MARK: - Recording

    private static func record(_ options: Options) -> Recording {
        let started = Date()
        let host = hostFacts()
        let clock = { Date().timeIntervalSince(started) }

        // The I/O trace blocks for its whole length, so it runs beside the sampling loop.
        let trace = Box<FileIOTrace>()
        let traceDone = DispatchSemaphore(value: 0)
        if options.io {
            DispatchQueue.global(qos: .utility).async {
                let result = PrivilegedHelper.shared.traceFileIO(seconds: min(options.seconds, 30))
                trace.value = result
                traceDone.signal()
            }
        }

        var processes: [Int32: Process] = [:]
        var order: [Int32] = []
        var tick = 0
        while true {
            let t = clock()
            let targets = resolve(options)
            let windows = onScreenWindows()
            let helperStats = needsHelper(targets) ? PrivilegedHelper.shared.processStats().map { Dictionary($0.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a }) } : nil
            for pid in targets {
                guard let ledger = ProcessLedger.sample(pid: pid) else { continue }
                let usage = rusage(pid)
                let helper = helperStats?[pid]
                if processes[pid] == nil {
                    processes[pid] = Process(pid: pid, name: name(pid))
                    order.append(pid)
                }
                processes[pid]?.samples.append(Sample(
                    t: t, cpuTime: ledger.cpuTime, footprint: ledger.footprint,
                    wakeups: usage.map { $0.ri_interrupt_wkups &+ $0.ri_pkg_idle_wkups },
                    energy: usage?.ri_energy_nj ?? helper?.energy,
                    diskRead: usage?.ri_diskio_bytesread ?? helper?.diskRead,
                    diskWritten: usage?.ri_diskio_byteswritten ?? helper?.diskWritten,
                    instructions: usage?.ri_instructions,
                    cycles: usage?.ri_cycles,
                    windows: windows[pid, default: 0]
                ))
            }
            if t >= options.seconds { break }
            tick += 1
            let next = started.addingTimeInterval(min(Double(tick) * options.interval, options.seconds))
            Thread.sleep(until: next)
        }
        if options.io { traceDone.wait() }

        var list = order.compactMap { processes[$0] }
        for index in list.indices { list[index].summary = summarize(list[index].samples) }
        return Recording(
            started: started, seconds: clock(), interval: options.interval, host: host, hostAtEnd: hostFacts(),
            processes: list, totals: total(list.compactMap(\.summary)), fileIO: trace.value
        )
    }

    // The processes to sample now: those named, re-resolved every interval so a restarted
    // process is picked up, plus their descendants with --tree.
    private static func resolve(_ options: Options) -> [Int32] {
        var found = options.pids
        if !options.names.isEmpty {
            let me = getpid() // the recorder is macmon too
            found += allPIDs().filter { $0 != me && options.names.contains(name($0)) }
        }
        if options.tree {
            var queue = found
            while let pid = queue.popLast() {
                let children = childPIDs(pid).filter { !found.contains($0) }
                found += children
                queue += children
            }
        }
        return Array(Set(found)).sorted()
    }

    // Asks the helper (a scan of every process) only for other users' processes that aren't the
    // helper itself: recording the helper must not keep it busy answering the recorder. The
    // ledger already gives every process's CPU time and memory.
    private static func needsHelper(_ pids: [Int32]) -> Bool {
        pids.contains { rusage($0) == nil && name($0) != "net.breatheoften.macstats.SMC.Helper" }
    }

    private static func summarize(_ samples: [Sample]) -> Summary? {
        guard let first = samples.first, let last = samples.last, last.t > first.t else { return nil }
        let seconds = last.t - first.t
        var summary = Summary()
        summary.seconds = seconds
        summary.cpuPercent = Double(last.cpuTime &- first.cpuTime) / 1e9 / seconds * 100
        for (a, b) in zip(samples, samples.dropFirst()) where b.t > a.t {
            summary.peakCPUPercent = max(summary.peakCPUPercent, Double(b.cpuTime &- a.cpuTime) / 1e9 / (b.t - a.t) * 100)
        }
        if let a = first.wakeups, let b = last.wakeups { summary.wakeupsPerSecond = Double(b &- a) / seconds }
        if let a = first.energy, let b = last.energy { summary.watts = Double(b &- a) / 1e9 / seconds }
        if let a = first.diskRead, let b = last.diskRead { summary.diskReadBytes = b &- a }
        if let a = first.diskWritten, let b = last.diskWritten { summary.diskWrittenBytes = b &- a }
        if let a = first.instructions, let b = last.instructions { summary.millionInstructionsPerSecond = Double(b &- a) / 1e6 / seconds }
        if let a = first.cycles, let b = last.cycles { summary.millionCyclesPerSecond = Double(b &- a) / 1e6 / seconds }
        summary.footprintMax = samples.map(\.footprint).max() ?? 0
        return summary
    }

    private static func total(_ summaries: [Summary]) -> Summary {
        var total = Summary()
        total.seconds = summaries.map(\.seconds).max() ?? 0
        total.cpuPercent = summaries.reduce(0) { $0 + $1.cpuPercent }
        total.peakCPUPercent = summaries.map(\.peakCPUPercent).max() ?? 0
        let wakeups = summaries.compactMap(\.wakeupsPerSecond), watts = summaries.compactMap(\.watts)
        total.wakeupsPerSecond = wakeups.isEmpty ? nil : wakeups.reduce(0, +)
        total.watts = watts.isEmpty ? nil : watts.reduce(0, +)
        total.footprintMax = summaries.reduce(0) { $0 + $1.footprintMax }
        let instructions = summaries.compactMap(\.millionInstructionsPerSecond), cycles = summaries.compactMap(\.millionCyclesPerSecond)
        total.millionInstructionsPerSecond = instructions.isEmpty ? nil : instructions.reduce(0, +)
        total.millionCyclesPerSecond = cycles.isEmpty ? nil : cycles.reduce(0, +)
        return total
    }

    private static func summaryLine(_ r: Recording) -> String {
        var line = String(format: "recorded %d processes for %.0f s: %.2f%% CPU", r.processes.count, r.seconds, r.totals.cpuPercent)
        if let w = r.totals.wakeupsPerSecond { line += String(format: ", %.1f wakeups/s", w) }
        if let w = r.totals.watts { line += String(format: ", %.3f W", w) }
        if let m = r.totals.millionInstructionsPerSecond { line += String(format: ", %.1f M instructions/s", m) }
        if r.host.displayAsleep || r.hostAtEnd.displayAsleep { line += " (display was asleep)" }
        return line + "\n"
    }

    // MARK: - System queries

    private static func hostFacts() -> Host {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let source = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo()?.takeRetainedValue())?.takeUnretainedValue() as String?
        return Host(
            model: String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            screenLocked: (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false,
            onBattery: source == kIOPMBatteryPowerKey,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    // Per process, its on-screen windows above the desktop other than status-bar items.
    private static func onScreenWindows() -> [Int32: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        let statusBar = Int(CGWindowLevelForKey(.statusWindow))
        var counts: [Int32: Int] = [:]
        for window in list {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  let layer = window[kCGWindowLayer as String] as? Int, layer != statusBar else { continue }
            counts[pid, default: 0] += 1
        }
        return counts
    }

    private static func rusage(_ pid: Int32) -> rusage_info_v6? {
        var usage = rusage_info_v6()
        let rc = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return rc == 0 ? usage : nil
    }

    private static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(max(0, Int(count))))
    }

    private static func childPIDs(_ pid: Int32) -> [Int32] {
        var pids = [pid_t](repeating: 0, count: 512)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(max(0, Int(count))))
    }

    // The executable's file name: unlike proc_name, readable for root's processes too, and not
    // cut at 32 characters (the helper is net.breatheoften.macstats.SMC.Helper).
    private static func name(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "pid \(pid)" }
        let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return (path as NSString).lastPathComponent
    }

    private static func usage(_ problem: String?) -> Int32 {
        let text = """
        usage: macmon record (--pid PID | --name NAME)... [--tree] [--seconds 60] [--interval 1] [--io] [--out FILE]
          Records CPU, memory, wakeups, energy and disk use of the named processes (and with
          --tree their descendants) and prints one JSON document, or writes it to FILE.
          --io also traces file I/O per process and file for the first 30 s (privileged helper).

        """
        if let problem { FileHandle.standardError.write(Data("macmon record: \(problem)\n".utf8)) }
        FileHandle.standardError.write(Data(text.utf8))
        return problem == nil ? 0 : 2
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("macmon record: \(message)\n".utf8))
        return 1
    }
}

// The trace's result, handed from the trace thread to the recording thread.
nonisolated private final class Box<T: Sendable>: Sendable {
    private let state = Mutex<T?>(nil)
    var value: T? {
        get { self.state.withLock { $0 } }
        set { self.state.withLock { $0 = newValue } }
    }
}
