import Foundation
import Darwin
import Synchronization

// A bounded trace of file I/O through the kernel's kdebug buffer (what `fs_usage` and Instruments'
// File Activity use; needs root, works with SIP on). Collects for a few seconds, sums per process
// and file, and always switches tracing off and frees the buffer before returning.
//
// The kernel has one trace buffer. If another tool (fs_usage, Instruments, ktrace) holds it in the
// foreground we report "busy" and leave it alone. A background owner (tailspin's always-on buffer)
// is taken over for the duration, as fs_usage does; the kernel hands the buffer back when we release it.
//
// Two views of the same activity:
// - logical: read/write system calls on files (bytes the process asked for, cache hits included),
//   named from the open that produced the descriptor or, failing that, the descriptor's current path;
// - disk: block I/O that reached the device, attributed to the issuing thread's process and named
//   from the vnode when the trace saw a path lookup for it.
final class FileIOTracer: Sendable {
    static let shared = FileIOTracer()
    static let maxSeconds = 30.0

    private let active = Atomic<Bool>(false)

    var isActive: Bool { self.active.load(ordering: .acquiring) }

    // The helper uses the kernel's one trace buffer for one thing at a time: a bounded trace here,
    // or a watch (watch.swift).
    func claim() -> Bool { self.active.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged }
    func unclaim() { self.active.store(false, ordering: .releasing) }

    func trace(seconds: Double) -> FileIOTrace {
        guard seconds.isFinite, seconds > 0 else { return .failure("invalid duration") }
        guard self.claim() else { return .failure("busy: a trace is already running") }
        defer { self.unclaim() }
        return KernelTrace.run(seconds: min(seconds, FileIOTracer.maxSeconds))
    }

    // Called on SIGTERM: never leave the kernel tracing after the helper is gone.
    func abort() {
        guard self.isActive else { return }
        Watcher.abort()
        KernelTrace.release()
    }
}

// MARK: - kdebug control

enum KernelTrace {
    // kd_buf from the kernel's private kdebug header (64-bit layout, stable for years).
    struct Event {
        var timestamp: UInt64
        var arg1: UInt64, arg2: UInt64, arg3: UInt64, arg4: UInt64
        var thread: UInt64
        var debugid: UInt32
        var cpuid: UInt32
        var unused: UInt64
    }

    // The kernel buffer is shared out between CPUs in units; at 16 MiB a busy few seconds (a million
    // events, mostly system calls) still dropped events, at 64 MiB none did. It exists only while tracing.
    static let bufferEvents: Int32 = 1_048_576 // 64 MiB of 64-byte events
    static let readEvents = 131_072              // our side: drained every 20 ms, in as many reads as needed
    static let readInterval: useconds_t = 20_000

    @discardableResult
    static func control(_ op: Int32, _ value: Int32 = 0, _ buffer: UnsafeMutableRawPointer? = nil, _ size: Int = 0) -> (errno: Int32, size: Int) {
        var mib: [Int32] = [CTL_KERN, KERN_KDEBUG, op, value]
        var length = size
        return sysctl(&mib, 4, buffer, &length, nil, 0) == 0 ? (0, length) : (errno, length)
    }

    // ktrace.state: 0 unconfigured, 1 foreground, 2 background.
    static func ktrace(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    static func release() {
        control(KERN_KDENABLE, 0)
        control(KERN_KDREMOVE)
    }

    static func run(seconds: Double) -> FileIOTrace {
        let state = ktrace("ktrace.state") ?? -1
        let owner = ktrace("ktrace.owning_pid") ?? 0
        if state == 1, owner != getpid(), owner > 0, kill(owner, 0) == 0 {
            return .failure("busy: kernel tracing is in use by \(processName(owner)) (\(owner))")
        }
        let tookOverBackground = state == 2

        if case let err = control(KERN_KDSETBUF, bufferEvents).errno, err != 0 {
            return .failure(err == EBUSY ? "busy: kernel tracing is in use" : "setbuf: \(String(cString: strerror(err)))")
        }
        // Everything from here on must end in release().
        defer { release() }
        if case let err = control(KERN_KDSETUP).errno, err != 0 { return .failure("setup: \(String(cString: strerror(err)))") }

        var filter = [UInt8](repeating: 0, count: 8192) // one bit per class/subclass
        for csc in [Code.fsrw, Code.dkrw, Code.syscalls, Code.traceData, Code.traceString, Code.traceInfo] { filter[csc >> 3] |= 1 << (csc & 7) }
        if case let err = filter.withUnsafeMutableBytes({ control(KERN_KDSET_TYPEFILTER, 0, $0.baseAddress, $0.count).errno }), err != 0 {
            return .failure("typefilter: \(String(cString: strerror(err)))")
        }

        var decoder = Decoder()
        decoder.seedThreads()
        let cpuBefore = helperCPU()

        if case let err = control(KERN_KDENABLE, 1).errno, err != 0 { return .failure("enable: \(String(cString: strerror(err)))") }
        let started = DispatchTime.now().uptimeNanoseconds
        var buffer = [Event](repeating: Event(timestamp: 0, arg1: 0, arg2: 0, arg3: 0, arg4: 0, thread: 0, debugid: 0, cpuid: 0, unused: 0), count: readEvents)
        func drain() {
            while true {
                let count = buffer.withUnsafeMutableBytes { control(KERN_KDREADTR, 0, $0.baseAddress, $0.count) }
                guard count.errno == 0 else { return }
                buffer.withUnsafeBufferPointer { decoder.consume($0.prefix(count.size)) }
                if count.size < buffer.count { return }
            }
        }
        while Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9 < seconds {
            usleep(readInterval)
            drain()
        }
        control(KERN_KDENABLE, 0)
        drain()
        let duration = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9

        return FileIOTrace(
            status: "ok", duration: duration, events: decoder.events, lost: decoder.lostEvents,
            tookOverBackgroundTrace: tookOverBackground, helperCPU: helperCPU() - cpuBefore,
            files: decoder.entries(limit: 300)
        )
    }

    static func helperCPU() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

func processName(_ pid: Int32) -> String {
    if pid == 0 { return "kernel_task" }
    var name = [CChar](repeating: 0, count: 256)
    let length = proc_name(pid, &name, UInt32(name.count))
    return length > 0 ? String(decoding: name.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "pid \(pid)"
}

// MARK: - Event codes

private enum Code {
    // class << 8 | subclass, for the type filter
    static let fsrw = 0x0301, dkrw = 0x0302, syscalls = 0x040C, traceData = 0x0700, traceString = 0x0701, traceInfo = 0x0702

    static let vfsLookup: UInt32 = 0x0301_0090 // FSDBG_CODE(DBG_FSRW, 36)
    static let newThread: UInt32 = 0x0700_0004 // TRACE_DATA_NEWTHREAD
    static let exec: UInt32 = 0x0700_0008 // TRACE_DATA_EXEC
    static let execName: UInt32 = 0x0701_0008 // TRACE_STRING_EXEC
    static let lostEvents: UInt32 = 0x0702_0008 // TRACE_LOST_EVENTS

    static let reads: Set<UInt32> = [3, 396, 153, 414, 120, 411, 540, 542]
    static let writes: Set<UInt32> = [4, 397, 154, 415, 121, 412, 541, 543, 485, 486, 487]
    static let opens: Set<UInt32> = [5, 398, 463, 464, 216, 441, 484, 479]
    static let closes: Set<UInt32> = [6, 399]

    static let dkioDone: UInt32 = 0x01, dkioRead: UInt32 = 0x02
}

// MARK: - Decoding

private struct Decoder {
    struct Key: Hashable { let pid: Int32; let path: String }
    struct FD: Hashable { let pid: Int32; let fd: UInt64 }
    struct Syscall { let number: UInt32; let fd: UInt64; let start: UInt64 }
    struct Lookup { var vnode: UInt64; var bytes: [UInt8] }
    struct Block { let pid: Int32?; let read: Bool; let size: UInt64; let start: UInt64 }

    var events = 0
    var lostEvents = false
    private var execNames: [Int32: String] = [:]

    private var totals: [Key: FileIOEntry] = [:]
    private var threadPID: [UInt64: Int32] = [:]
    private var syscalls: [UInt64: Syscall] = [:]       // by thread
    private var lookups: [UInt64: Lookup] = [:]         // by thread, while a path is arriving in pieces
    private var lastLookup: [UInt64: (path: String, vnode: UInt64)] = [:] // by thread, the last path it looked up
    private var vnodePaths: [UInt64: String] = [:]
    private var fdPaths: [FD: String?] = [:]            // nil: not a file (socket, pipe) or gone
    private var blocks: [UInt64: Block] = [:]           // by buffer
    private let ticksToNanoseconds: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.ticksToNanoseconds = Double(timebase.numer) / Double(timebase.denom)
    }

    // Threads that already exist; new ones arrive as TRACE_DATA_NEWTHREAD events.
    mutating func seedThreads() {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var threads = [UInt64](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, Int(count))) + [0] {
            let bytes = proc_pidinfo(pid, 28 /* PROC_PIDLISTTHREADIDS, private */, 0, &threads, Int32(threads.count * 8))
            for thread in threads.prefix(Int(bytes) / 8) { self.threadPID[thread] = pid }
            if bytes > 0 { self.execNames[pid] = processName(pid) } // in case it exits during the trace
        }
    }

    mutating func consume(_ events: Slice<UnsafeBufferPointer<KernelTrace.Event>>) {
        for event in events { self.consume(event) }
    }

    private mutating func consume(_ e: KernelTrace.Event) {
        self.events += 1
        let id = e.debugid & 0xFFFF_FFFC
        let start = e.debugid & 1 != 0, end = e.debugid & 2 != 0
        switch e.debugid >> 16 {
        case 0x040C:
            let number = (id & 0xFFFF) >> 2
            if start {
                self.syscalls[e.thread] = Syscall(number: number, fd: e.arg1, start: e.timestamp)
                if Code.opens.contains(number) { self.lastLookup[e.thread] = nil }
            } else if end, let call = self.syscalls.removeValue(forKey: e.thread), call.number == number {
                let pid = Int32(truncatingIfNeeded: e.arg4)
                self.threadPID[e.thread] = pid
                self.syscallEnded(call, pid: pid, error: e.arg1, result: e.arg2, at: e.timestamp, thread: e.thread)
            }
        case 0x0301 where id == Code.vfsLookup:
            var lookup = start ? Lookup(vnode: e.arg1, bytes: []) : (self.lookups[e.thread] ?? Lookup(vnode: 0, bytes: []))
            for (index, word) in [e.arg1, e.arg2, e.arg3, e.arg4].enumerated() where !(start && index == 0) {
                withUnsafeBytes(of: word.littleEndian) { lookup.bytes.append(contentsOf: $0) }
            }
            if end {
                self.lookups[e.thread] = nil
                let raw = String(decoding: lookup.bytes.prefix { $0 != 0 }, as: UTF8.self)
                let path = raw.hasPrefix("private/") ? "/" + raw : raw
                if !path.isEmpty {
                    self.lastLookup[e.thread] = (path, lookup.vnode)
                    if lookup.vnode != 0 { self.vnodePaths[lookup.vnode] = path }
                }
            } else {
                self.lookups[e.thread] = lookup
            }
        case 0x0302:
            let flags = (id & 0xFFFF) >> 2
            if flags & Code.dkioDone == 0 {
                self.blocks[e.arg1] = Block(pid: self.threadPID[e.thread], read: flags & Code.dkioRead != 0, size: e.arg4, start: e.timestamp)
            } else if let block = self.blocks.removeValue(forKey: e.arg1) {
                let path = self.vnodePaths[e.arg2] ?? (e.arg2 == 0 ? "(file system metadata)" : "(file opened before the trace)")
                let bytes = block.size &- min(block.size, e.arg3) // resid
                let time = self.nanoseconds(e.timestamp &- block.start)
                self.add(Key(pid: block.pid ?? -1, path: path)) {
                    if block.read { $0.diskRead += bytes } else { $0.diskWritten += bytes }
                    $0.diskOps += 1
                    $0.diskTime += time
                }
            }
        case 0x0700 where id == Code.newThread:
            self.threadPID[e.arg1] = Int32(truncatingIfNeeded: e.arg2)
        case 0x0700 where id == Code.exec:
            self.threadPID[e.thread] = Int32(truncatingIfNeeded: e.arg1)
        case 0x0701 where id == Code.execName:
            // A process started; name it now in case it exits before the trace ends.
            if let pid = self.threadPID[e.thread] {
                var bytes: [UInt8] = []
                for word in [e.arg1, e.arg2, e.arg3, e.arg4] { withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) } }
                let name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                if !name.isEmpty { self.execNames[pid] = name }
            }
        case 0x0702 where id == Code.lostEvents:
            self.lostEvents = true
        default:
            break
        }
    }

    private mutating func syscallEnded(_ call: Syscall, pid: Int32, error: UInt64, result: UInt64, at time: UInt64, thread: UInt64) {
        let number = call.number
        if Code.opens.contains(number) {
            let lookup = self.lastLookup.removeValue(forKey: thread)
            guard error == 0 else { return }
            // The lookup path is as the caller passed it (often relative to a directory); the
            // descriptor's own path is absolute when it is still open.
            if let path = Decoder.currentPath(pid: pid, fd: result) ?? lookup.map({ self.absolute($0.path, call: call, pid: pid) }) {
                self.fdPaths[FD(pid: pid, fd: result)] = .some(path)
                if let vnode = lookup?.vnode, vnode != 0 { self.vnodePaths[vnode] = path }
            }
            return
        }
        if Code.closes.contains(number) {
            self.fdPaths[FD(pid: pid, fd: call.fd)] = nil
            return
        }
        let read = Code.reads.contains(number)
        guard read || Code.writes.contains(number), error == 0 else { return }
        let key = FD(pid: pid, fd: call.fd)
        if self.fdPaths[key] == nil { self.fdPaths[key] = .some(Decoder.currentPath(pid: pid, fd: call.fd)) }
        guard let path = self.fdPaths[key] ?? nil else {
            return // a socket or pipe, or closed before we could look
        }
        let elapsed = self.nanoseconds(time &- call.start)
        self.add(Key(pid: pid, path: path)) {
            if read { $0.read += result } else { $0.written += result }
            $0.calls += 1
            $0.callTime += elapsed
        }
    }

    // A lookup path is as the caller passed it, or a symlink's target: "HomeScreen" from openat()
    // in a directory, "private/var/..." after following /var. Join the first with the directory's
    // path; the root symlinks (/var, /etc, /tmp) point into /private.
    private func absolute(_ path: String, call: Syscall, pid: Int32) -> String {
        guard !path.hasPrefix("/") else { return path }
        if path.hasPrefix("private/") { return "/" + path }
        let atCurrentDirectory = UInt64(bitPattern: -2) // AT_FDCWD
        if call.number == 463 || call.number == 464, call.fd != atCurrentDirectory,
           let directory = (self.fdPaths[FD(pid: pid, fd: call.fd)] ?? nil) ?? Decoder.currentPath(pid: pid, fd: call.fd) {
            return directory + "/" + path
        }
        return path
    }

    // The descriptor's path right now, for files opened before the trace started.
    private static func currentPath(pid: Int32, fd: UInt64) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, Int32(truncatingIfNeeded: fd), PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func nanoseconds(_ ticks: UInt64) -> UInt64 { UInt64(Double(ticks) * self.ticksToNanoseconds) }

    private mutating func add(_ key: Key, _ update: (inout FileIOEntry) -> Void) {
        // /System/Volumes/Data/Users/x is /Users/x through a firmlink; list the file once.
        let firmlinked = "/System/Volumes/Data"
        let key = key.path.hasPrefix(firmlinked + "/") ? Key(pid: key.pid, path: String(key.path.dropFirst(firmlinked.count))) : key
        var entry = self.totals[key] ?? FileIOEntry(pid: key.pid, process: "", path: key.path)
        update(&entry)
        self.totals[key] = entry
    }

    func entries(limit: Int) -> [FileIOEntry] {
        var names: [Int32: String] = [:]
        return self.totals.values
            .sorted { $0.read + $0.written + $0.diskRead + $0.diskWritten > $1.read + $1.written + $1.diskRead + $1.diskWritten }
            .prefix(limit)
            .map { entry in
                var entry = entry
                if names[entry.pid] == nil {
                    let current = processName(entry.pid)
                    names[entry.pid] = entry.pid < 0 ? "unknown" : current.hasPrefix("pid ") ? (self.execNames[entry.pid] ?? current) : current
                }
                entry.process = names[entry.pid] ?? ""
                return entry
            }
    }
}

private extension FileIOTrace {
    static func failure(_ status: String) -> FileIOTrace {
        FileIOTrace(status: status, duration: 0, events: 0, lost: false, tookOverBackgroundTrace: false, helperCPU: 0, files: [])
    }
}
