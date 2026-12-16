import Foundation

// Per-process accounting from the kernel's resource ledgers, via the private `ledger()` call
// (exported by libSystem, looked up at runtime). Unlike task ports or `proc_pid_rusage`, any
// unsandboxed process may read every process's ledger, root's included, with one cheap call per
// process: CPU time, memory footprint, and graphics and Neural Engine memory. Not here: disk reads,
// and the per-task energy that `proc_pid_rusage` reports (the ledger only has "billed" energy,
// a different and much smaller figure); those still come from the privileged helper.
nonisolated public enum ProcessLedger {
    // One process's counters. Times and energy are cumulative since the process started; memory
    // is current. Compressed memory is counted at its uncompressed size, as `footprint` does.
    public struct Sample: Sendable, Equatable {
        public let pid: Int32
        public let cpuTime: UInt64      // ns
        public let footprint: UInt64    // bytes, what Activity Monitor calls Memory
        public let graphics: UInt64     // bytes of graphics memory in the footprint
        public let neural: UInt64       // bytes of Neural Engine memory in the footprint
    }
    
    // Graphics memory charged to a process's footprint, in bytes.
    public struct Graphics: Sendable, Equatable {
        public let resident: UInt64
        public let compressed: UInt64
        public var total: UInt64 { self.resident + self.compressed }
    }
    
    // From XNU osfmk/kern/ledger.h.
    private static let ledgerInfo: Int32 = 0
    private static let ledgerEntryInfo: Int32 = 1
    private static let ledgerTemplateInfo: Int32 = 2
    private static let nameLength = 32
    private static let templateInfoSize = 3 * 32  // name, group, units
    private static let entryInfoSize = 6 * 8      // balance, credit, debit, limit, refill period, last refill
    private static let infoSize = 32 + 8 + 8      // name, id, entry count
    
    private typealias Function = @convention(c) (Int32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
    
    private enum Entry: String, CaseIterable {
        case cpuTime = "cpu_time"
        case footprint = "phys_footprint"
        case graphics = "graphics_footprint"
        case graphicsCompressed = "graphics_footprint_compressed"
        case neural = "neural_footprint"
        case neuralCompressed = "neural_footprint_compressed"
    }
    
    private struct Layout: Sendable {
        let count: Int
        let index: [String: Int]
        
        func balance(_ entry: Entry, in entries: [UInt8], read: Int) -> UInt64? {
            guard let i = self.index[entry.rawValue], i < read else { return nil }
            return UInt64(max(0, entries.withUnsafeBytes { $0.load(fromByteOffset: i * ProcessLedger.entryInfoSize, as: Int64.self) }))
        }
    }
    
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(info.denom, 1)))
    }()
    
    private static let function: Function? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ledger") else {
            error("ledger() is unavailable; per-process ledger data is hidden")
            return nil
        }
        return unsafeBitCast(symbol, to: Function.self)
    }()
    
    // Entry indices differ between kernels, so they are looked up by name once.
    private static let layout: Layout? = {
        guard let ledger = ProcessLedger.function else { return nil }
        var info = [UInt8](repeating: 0, count: ProcessLedger.infoSize)
        let pid = UnsafeMutableRawPointer(bitPattern: Int(getpid()))
        guard info.withUnsafeMutableBytes({ ledger(ProcessLedger.ledgerInfo, pid, $0.baseAddress, nil) }) == 0 else { return nil }
        var count = Int32(info.withUnsafeBytes { $0.load(fromByteOffset: 40, as: Int64.self) })
        guard count > 0, count < 1024 else { return nil }
        
        var templates = [UInt8](repeating: 0, count: Int(count) * ProcessLedger.templateInfoSize)
        guard templates.withUnsafeMutableBytes({ buffer in
            withUnsafeMutablePointer(to: &count) { ledger(ProcessLedger.ledgerTemplateInfo, buffer.baseAddress, $0, nil) }
        }) == 0 else { return nil }
        
        let wanted = Set(Entry.allCases.map(\.rawValue))
        var index: [String: Int] = [:]
        for i in 0..<Int(count) {
            let start = i * ProcessLedger.templateInfoSize
            let name = String(decoding: templates[start..<start + ProcessLedger.nameLength].prefix { $0 != 0 }, as: UTF8.self)
            if wanted.contains(name) { index[name] = i }
        }
        let missing = wanted.subtracting(index.keys)
        if !missing.isEmpty { error("ledger lacks \(missing.sorted()); those values are hidden") }
        return Layout(count: Int(count), index: index)
    }()
    
    // Nil when the process is gone, the ledger can't be read (e.g. inside a sandbox) or the
    // kernel lacks the entries; never a made-up zero.
    public static func sample(pid: Int32) -> Sample? {
        guard let ledger = ProcessLedger.function, let layout = ProcessLedger.layout, pid >= 0 else { return nil }
        var count = Int32(layout.count)
        var entries = [UInt8](repeating: 0, count: layout.count * ProcessLedger.entryInfoSize)
        let target = UnsafeMutableRawPointer(bitPattern: Int(pid))
        let result = entries.withUnsafeMutableBytes { buffer in
            withUnsafeMutablePointer(to: &count) { ledger(ProcessLedger.ledgerEntryInfo, target, buffer.baseAddress, $0) }
        }
        guard result == 0 else { return nil }
        let read = Int(count)
        // cpu_time is labelled ns but counts mach ticks (checked against CLOCK_PROCESS_CPUTIME_ID).
        guard let ticks = layout.balance(.cpuTime, in: entries, read: read),
              let footprint = layout.balance(.footprint, in: entries, read: read) else { return nil }
        let graphics = (layout.balance(.graphics, in: entries, read: read) ?? 0) + (layout.balance(.graphicsCompressed, in: entries, read: read) ?? 0)
        let neural = (layout.balance(.neural, in: entries, read: read) ?? 0) + (layout.balance(.neuralCompressed, in: entries, read: read) ?? 0)
        return Sample(pid: pid, cpuTime: ticks / ProcessLedger.timebase.denom * ProcessLedger.timebase.numer
                      + ticks % ProcessLedger.timebase.denom * ProcessLedger.timebase.numer / ProcessLedger.timebase.denom,
                      footprint: footprint, graphics: graphics, neural: neural)
    }
    
    public static func graphics(pid: Int32) -> Graphics? {
        guard let ledger = ProcessLedger.function, let layout = ProcessLedger.layout, pid > 0 else { return nil }
        var count = Int32(layout.count)
        var entries = [UInt8](repeating: 0, count: layout.count * ProcessLedger.entryInfoSize)
        let target = UnsafeMutableRawPointer(bitPattern: Int(pid))
        let result = entries.withUnsafeMutableBytes { buffer in
            withUnsafeMutablePointer(to: &count) { ledger(ProcessLedger.ledgerEntryInfo, target, buffer.baseAddress, $0) }
        }
        guard result == 0, let resident = layout.balance(.graphics, in: entries, read: Int(count)) else { return nil }
        return Graphics(resident: resident, compressed: layout.balance(.graphicsCompressed, in: entries, read: Int(count)) ?? 0)
    }
    
    // Every process's CPU time and memory, with names, as ProcessStats (disk and energy are 0).
    public static func processStats() -> [ProcessStats]? {
        guard ProcessLedger.layout != nil else { return nil }
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        return pids.prefix(Int(count)).compactMap { pid in
            ProcessLedger.sample(pid: pid).map {
                ProcessStats(pid: pid, name: ProcessLedger.name(pid), cpuTime: $0.cpuTime, memory: $0.footprint,
                             diskRead: 0, diskWritten: 0, energy: 0)
            }
        }
    }
    
    // The executable's name; `proc_pidpath` and `sysctl` work for every user's processes.
    public static func name(_ pid: Int32) -> String {
        if pid == 0 { return "kernel_task" }
        var path = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        if length > 0 {
            let full = String(decoding: path.prefix(Int(length)), as: UTF8.self)
            return URL(fileURLWithPath: full).lastPathComponent
        }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 {
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if !name.isEmpty { return name }
        }
        return "\(pid)"
    }
}
