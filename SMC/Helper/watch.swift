import Foundation
import Darwin
import Synchronization

// A watch: follows one process and everything descended from it through the kernel's trace, and
// writes what they do to a file the caller opened, one JSON object to a line, as it happens. The
// lines are provable's observer format (`provable prove --observer`; provable's
// crates/provable_cli/src/observe.rs): `observer` (ready, covers), `fork`, `exec`, `exit`, `open`
// (mode, `ok: false` for a failed open, `resolved: false` for a path it could not make whole),
// `lost`, `expiring`, and last `observed` with why it ended. With `looks`, also `look`: a file
// asked about and not opened (stat, lstat, access, getattrlist, readlink and their `*at` forms),
// with `ok` and `resolved` as an open has them, written once per process for the same path and
// outcome (`dedupes` on the first line says so): a build that is up to date opens none of its
// sources, it only asks about them.
//
// It lasts as long as the caller holds it: until the caller stops it, its connection closes, or the
// backstop passes (an hour after it started or was last renewed). However it ends, the kernel's
// tracing is switched off and its buffer freed before the last line is written.
//
// The kernel traces the whole machine (its per-process filter doesn't follow children), so every
// event is read and those of other processes dropped on arrival. Paths come from the kernel's
// lookup of each open, not from asking for the descriptor's path later: by the time the trace is
// read the descriptor may be closed or reused for another file.
final class Watcher: Sendable {
    static let backstop: Double = 3600
    static let warning: Double = 300
    static let bufferEvents: Int32 = 1_048_576  // 64 MiB of 64-byte events: measured, 16 MiB drops
    static let readInterval: useconds_t = 10_000
    static let covers = ["fork", "exec", "exit", "open", "lost"]
    static let coversWithLooks = covers + ["look"]

    private struct Control {
        var deadline: UInt64            // uptime ns
        var stop: String?               // why it is ending, once it is
        var warned = false
    }

    private static let current = Mutex<Watcher?>(nil)

    private let connection: ObjectIdentifier
    private let control: Mutex<Control>
    private let finished = DispatchSemaphore(value: 0)

    private init(connection: ObjectIdentifier) {
        self.connection = connection
        self.control = Mutex(Control(deadline: Watcher.now() + UInt64(Watcher.backstop * 1e9)))
    }

    static var isActive: Bool { self.current.withLock { $0 != nil } }

    // Starts a watch for `connection`. Returns nil once the first line (ready) is written, or why it
    // can't watch (the first line then says so too, when the output could be written).
    static func start(root: Int32, under: [String], looks: Bool, output: FileHandle, connection: ObjectIdentifier) -> String? {
        let fd = output.fileDescriptor
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return "the output is not a regular file" }
        let out = Output(fd: fd, handle: output)
        guard root > 0, kill(root, 0) == 0 || errno == EPERM else {
            out.line(Line.observer(ready: false, why: "no process \(root)"))
            return "no process \(root)"
        }
        // Folders whose programs are followed however they were started: absolute, real, not the root.
        guard under.count <= 16 else { out.line(Line.observer(ready: false, why: "more than 16 folders")); return "more than 16 folders" }
        var folders: [String] = []
        for folder in under {
            guard folder.hasPrefix("/"), let real = realpath(folder, nil) else {
                out.line(Line.observer(ready: false, why: "no folder \(folder)"))
                return "no folder \(folder)"
            }
            let path = String(cString: real)
            free(real)
            guard path != "/" else { out.line(Line.observer(ready: false, why: "the root is not a folder to follow")); return "the root is not a folder to follow" }
            folders.append(path)
        }
        guard FileIOTracer.shared.claim() else {
            out.line(Line.observer(ready: false, why: "busy: the helper is already tracing"))
            return "busy: the helper is already tracing"
        }
        let watcher = Watcher(connection: connection)
        self.current.withLock { $0 = watcher }
        let ready = Ready()
        let thread = Thread {
            watcher.run(root: root, under: folders, looks: looks, out: out) { why in ready.set(why) }
        }
        thread.qualityOfService = .utility
        thread.start()
        return ready.wait()
    }

    static func renew(connection: ObjectIdentifier) -> Bool {
        guard let watcher = self.current.withLock({ $0 }), watcher.connection == connection else { return false }
        watcher.control.withLock {
            $0.deadline = Watcher.now() + UInt64(Watcher.backstop * 1e9)
            $0.warned = false
        }
        return true
    }

    // Ends the watch and waits (up to 5 s) for its last line.
    static func stop(connection: ObjectIdentifier, reason: String) -> Bool {
        guard let watcher = self.current.withLock({ $0 }), watcher.connection == connection else { return false }
        watcher.end(reason)
        return watcher.finished.wait(timeout: .now() + 5) == .success
    }

    // The caller's connection closed: nothing holds the watch any more.
    static func connectionClosed(_ connection: ObjectIdentifier) {
        guard let watcher = self.current.withLock({ $0 }), watcher.connection == connection else { return }
        watcher.end("client gone")
    }

    // The helper is being stopped: end now and give the last line a moment.
    static func abort() {
        guard let watcher = self.current.withLock({ $0 }) else { return }
        watcher.end("helper stopped")
        _ = watcher.finished.wait(timeout: .now() + 1)
    }

    private func end(_ reason: String) {
        self.control.withLock { if $0.stop == nil { $0.stop = reason } }
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    // MARK: the watch's own thread

    private func run(root: Int32, under: [String], looks: Bool, out: Output, ready: (String?) -> Void) {
        defer {
            Watcher.current.withLock { $0 = nil }
            FileIOTracer.shared.unclaim()
            self.finished.signal()
        }
        func fail(_ why: String) {
            out.line(Line.observer(ready: false, why: why))
            ready(why)
        }
        let state = KernelTrace.ktrace("ktrace.state") ?? -1
        let owner = KernelTrace.ktrace("ktrace.owning_pid") ?? 0
        if state == 1, owner != getpid(), owner > 0, kill(owner, 0) == 0 {
            return fail("busy: kernel tracing is in use by \(processName(owner)) (\(owner))")
        }
        if case let err = KernelTrace.control(KERN_KDSETBUF, Watcher.bufferEvents).errno, err != 0 {
            return fail(err == EBUSY ? "busy: kernel tracing is in use" : "setbuf: \(String(cString: strerror(err)))")
        }
        // Everything from here on must end in release().
        defer { KernelTrace.release() }
        if case let err = KernelTrace.control(KERN_KDSETUP).errno, err != 0 { return fail("setup: \(String(cString: strerror(err)))") }
        var filter = [UInt8](repeating: 0, count: 8192)
        for csc in [Kind.fsrw, Kind.bsdProc, Kind.syscalls, Kind.traceData, Kind.traceInfo] { filter[csc >> 3] |= 1 << (csc & 7) }
        if case let err = filter.withUnsafeMutableBytes({ KernelTrace.control(KERN_KDSET_TYPEFILTER, 0, $0.baseAddress, $0.count).errno }), err != 0 {
            return fail("typefilter: \(String(cString: strerror(err)))")
        }

        var tree = Tree(root: root, under: under, looks: looks)
        let cpuBefore = KernelTrace.helperCPU()
        if case let err = KernelTrace.control(KERN_KDENABLE, 1).errno, err != 0 { return fail("enable: \(String(cString: strerror(err)))") }
        let from = tree.clock.wallNow()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard out.line(Line.observer(ready: true, version: version, under: under, looks: looks)) else { return ready("the output can't be written") }
        ready(nil)

        var buffer = [KernelTrace.Event](repeating: KernelTrace.Event(timestamp: 0, arg1: 0, arg2: 0, arg3: 0, arg4: 0, thread: 0, debugid: 0, cpuid: 0, unused: 0),
                                         count: 131_072)
        func drain() {
            while true {
                let count = buffer.withUnsafeMutableBytes { KernelTrace.control(KERN_KDREADTR, 0, $0.baseAddress, $0.count) }
                guard count.errno == 0 else { return }
                buffer.withUnsafeBufferPointer { for event in $0.prefix(count.size) { tree.consume(event) } }
                if count.size < buffer.count { return }
            }
        }
        var ended = "lease"
        while true {
            usleep(Watcher.readInterval)
            drain()
            tree.settle()
            if !tree.lines.isEmpty {
                if !out.write(tree.lines) { ended = "the output can't be written"; break }
                tree.lines.removeAll(keepingCapacity: true)
            }
            let (stop, warn) = self.control.withLock { control -> (String?, UInt64?) in
                let now = Watcher.now()
                if control.stop == nil, now >= control.deadline { control.stop = "backstop" }
                if !control.warned, control.deadline > now, control.deadline - now <= UInt64(Watcher.warning * 1e9) {
                    control.warned = true
                    return (control.stop, control.deadline - now)
                }
                return (control.stop, nil)
            }
            if let warn {
                let at = tree.clock.wallNow()
                out.line("{\"kind\":\"expiring\",\"at_ms\":\(at),\"deadline_ms\":\(at + Int64(warn / 1_000_000))}")
            }
            if let stop { ended = stop; break }
        }
        KernelTrace.control(KERN_KDENABLE, 0)
        drain()
        tree.settle(all: true)
        KernelTrace.release()
        _ = out.write(tree.lines)
        let cpu = KernelTrace.helperCPU() - cpuBefore
        out.line("{\"kind\":\"observed\",\"from_ms\":\(from),\"to_ms\":\(tree.clock.wallNow()),\"events\":\(tree.written),\"ended\":\(Line.string(ended))"
                 + ",\"kernel_events\":\(tree.kernelEvents),\"kernel_events_of_tree\":\(tree.kernelEventsOfTree),\"kernel_events_by_kind\":{\"syscalls\":\(tree.kernelByKind[0]),\"file_system\":\(tree.kernelByKind[1]),\"other\":\(tree.kernelByKind[2])},\"helper_cpu_s\":\((cpu * 1000).rounded() / 1000)}")
    }
}

// What the watch's thread says once it is watching, or why it can't.
private final class Ready: Sendable {
    private let value = Mutex<String?>(nil)
    private let said = DispatchSemaphore(value: 0)
    func set(_ why: String?) { self.value.withLock { $0 = why }; self.said.signal() }
    func wait() -> String? { self.said.wait(); return self.value.withLock { $0 } }
}

// The caller's file. Each line goes out in one write, so a reader sees whole lines.
private final class Output: Sendable {
    let fd: Int32
    let handle: FileHandle // keeps the descriptor open

    init(fd: Int32, handle: FileHandle) {
        self.fd = fd
        self.handle = handle
    }

    @discardableResult
    func line(_ text: String) -> Bool { self.write(Array((text + "\n").utf8)) }

    func write(_ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(self.fd, $0.baseAddress! + offset, bytes.count - offset) }
            if n < 0 { if errno == EINTR { continue }; return false }
            offset += n
        }
        return true
    }
}

private enum Line {
    static func observer(ready: Bool, why: String? = nil, version: String = "", under: [String] = [], looks: Bool = false) -> String {
        var line = "{\"kind\":\"observer\",\"name\":\"macmon\",\"version\":\(string(version)),\"ready\":\(ready)"
        if let why { line += ",\"why\":\(string(why))" }
        if ready {
            line += ",\"covers\":[\((looks ? Watcher.coversWithLooks : Watcher.covers).map { string($0) }.joined(separator: ","))]"
            // A look is written once per process for the same path, ok and resolved.
            if looks { line += ",\"dedupes\":[\"look\"]" }
            // Who is followed: the root's descendants, and with folders, their programs however started.
            line += ",\"follows\":[\"descendants\"\(under.isEmpty ? "" : ",\"programs_under\",\"services_of_those\"")]"
            if !under.isEmpty { line += ",\"under\":[\(under.map { string($0) }.joined(separator: ","))]" }
        }
        return line + "}"
    }

    static func string(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }
}

// The process the system holds responsible for another (an app for its XPC services). A private
// call of libsystem's, looked up at run time; without it services aren't adopted.
private enum Responsibility {
    private typealias Call = @convention(c) (pid_t) -> pid_t
    private static let call: Call? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Call.self) }

    static func pid(for pid: Int32) -> Int32? {
        guard let call = self.call else { return nil }
        let responsible = call(pid)
        return responsible > 0 ? responsible : nil
    }
}

// class << 8 | subclass, for the type filter, and the event codes read.
private enum Kind {
    static let fsrw = 0x0301, bsdProc = 0x0401, syscalls = 0x040C, traceData = 0x0700, traceInfo = 0x0702
    static let vfsLookup: UInt32 = 0x0301_0090  // FSDBG_CODE(DBG_FSRW, 36)
    static let exit: UInt32 = 0x0401_0004       // BSDDBG_CODE(DBG_BSD_PROC, BSD_PROC_EXIT)
    static let newThread: UInt32 = 0x0700_0004  // TRACE_DATA_NEWTHREAD: arg1 thread, arg2 its process
    static let exec: UInt32 = 0x0700_0008       // TRACE_DATA_EXEC: arg1 process
    static let lost: UInt32 = 0x0702_0008       // TRACE_LOST_EVENTS

    // open(2) and its variants, by where their flags are (arguments 2, 3 or 4); close(2).
    static let flagsInArg2: Set<UInt32> = [5, 398, 216]       // open, open_nocancel, open_dprotected_np
    static let flagsInArg3: Set<UInt32> = [463, 464, 479]     // openat, openat_nocancel, openbyid_np
    static let flagsInArg4: Set<UInt32> = [441, 484]          // guarded_open_np, guarded_open_dprotected_np
    static let opens = flagsInArg2.union(flagsInArg3).union(flagsInArg4)
    static let closes: Set<UInt32> = [6, 399]
    // Calls that ask about a file without opening it: the path in argument 1 (access, readlink,
    // stat, lstat, getattrlist, stat64, lstat64, stat64_extended, lstat64_extended), or in argument
    // 2 after a folder's descriptor (faccessat, fstatat, fstatat64, readlinkat, getattrlistat).
    static let looksAtPath: Set<UInt32> = [33, 58, 188, 190, 220, 338, 340, 341, 342]
    static let looksAt: Set<UInt32> = [466, 469, 470, 473, 476]
    static let looks = looksAtPath.union(looksAt)
    static let chdir: UInt32 = 12, fchdir: UInt32 = 13
    static let posixSpawn: UInt32 = 244
    static let threadChdirs: Set<UInt32> = [348, 349]         // __pthread_chdir, __pthread_fchdir: one thread's own
    static let atCurrentDirectory = UInt64(bitPattern: -2)    // AT_FDCWD
}

// Wall-clock milliseconds from the trace's timestamps (mach absolute time).
private struct Clock {
    let wallMs: Double
    let ticks: UInt64
    let msPerTick: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.msPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e6
        self.ticks = mach_absolute_time()
        self.wallMs = Date().timeIntervalSince1970 * 1000
    }

    func wall(_ timestamp: UInt64) -> Int64 { Int64((self.wallMs + (Double(timestamp) - Double(self.ticks)) * self.msPerTick).rounded()) }
    func wallNow() -> Int64 { self.wall(mach_absolute_time()) }
}

// The followed processes and what the trace says of them, turned into lines.
private struct Tree {
    struct Open { let number: UInt32; let a1, a2, a3, a4: UInt64; var lookups: [[UInt8]] = [] }

    let clock = Clock()
    var lines: [UInt8] = []
    var written = 0
    var kernelEvents = 0
    var kernelEventsOfTree = 0
    var kernelByKind: [Int] = [0, 0, 0]          // system calls, file-system events, the rest

    private var members: Set<Int32> = []          // the root and its descendants, alive
    private var parents: [Int32: Int32] = [:]     // of members
    private var processes: Set<Int32> = []        // every process with a known thread
    private var threadPID: [UInt64: Int32] = [:]
    private var opens: [UInt64: Open] = [:]       // members' open and close calls, by thread
    private var lookup: [UInt64: [UInt8]] = [:]   // a path arriving in pieces, by thread
    private var fds: [Int32: [UInt64: String]] = [:]
    private var exits: [Int32: UInt64] = [:]      // members that may have exited, since when
    private var latest: UInt64 = 0                // the newest kernel time read
    // Members' working directories, followed from the trace so a relative path can be joined after
    // the process is gone. Not sure: inherited at a fork (posix_spawn may change it without a
    // system call), or a thread changed its own; until an exec or chdir makes it sure again.
    private var cwd: [Int32: (path: String, sure: Bool)] = [:]
    // Members' threads inside posix_spawn.
    private var spawning: Set<UInt64> = []
    // How long after a possible exit (in the trace) it is decided. The trace is read as the CPUs
    // commit it: on a busy machine a process's last events, from another CPU, can arrive in a later
    // read than events a few milliseconds newer. At 2 ms a short-lived process (a `cat` that runs for a millisecond
    // after its exec) was now and then ended before its opens were read, and they were dropped.
    private static let settleDelay: UInt64 = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return UInt64(50e6 * Double(timebase.denom) / Double(timebase.numer))
    }()

    private let under: [String]                    // folders whose programs are adopted
    private let looks: Bool                        // write `look` lines
    private var looked: [Int32: Set<String>] = [:] // each process's looks written (path, ok, resolved)
    private var apps: Set<Int32> = []              // adopted programs: their services are adopted too

    init(root: Int32, under: [String], looks: Bool) {
        self.under = under.map { Tree.normal($0) }
        self.looks = looks
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 256)
        let count = Int(max(0, proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))))
        var children: [Int32: [Int32]] = [:]
        var threads = [UInt64](repeating: 0, count: 4096)
        for pid in pids.prefix(count) {
            var info = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 {
                children[Int32(info.pbi_ppid), default: []].append(pid)
                self.parents[pid] = Int32(info.pbi_ppid)
            }
            let bytes = proc_pidinfo(pid, 28 /* PROC_PIDLISTTHREADIDS, private */, 0, &threads, Int32(threads.count * 8))
            for thread in threads.prefix(Int(max(0, bytes)) / 8) { self.threadPID[thread] = pid }
            self.processes.insert(pid)
        }
        var stack = [root]
        while let pid = stack.popLast() {
            if self.members.insert(pid).inserted { stack += children[pid] ?? [] }
        }
        self.parents = self.parents.filter { self.members.contains($0.key) }
        for pid in self.members { if let path = Tree.workingDirectory(pid) { self.cwd[pid] = (path, true) } }
    }

    mutating func consume(_ e: KernelTrace.Event) {
        self.kernelEvents += 1
        if e.timestamp > self.latest { self.latest = e.timestamp }
        let id = e.debugid & 0xFFFF_FFFC
        let start = e.debugid & 1 != 0, end = e.debugid & 2 != 0
        let kind = Int(e.debugid >> 16)
        self.kernelByKind[kind == Kind.syscalls ? 0 : kind == Kind.fsrw ? 1 : 2] += 1
        switch kind {
        case Kind.syscalls:
            let number = (id & 0xFFFF) >> 2
            if start {
                guard let pid = self.threadPID[e.thread], self.members.contains(pid) else { return }
                self.kernelEventsOfTree += 1
                if Kind.threadChdirs.contains(number) { self.cwd[pid]?.sure = false }
                if number == Kind.posixSpawn { self.spawning.insert(e.thread) }
                if Kind.opens.contains(number) || Kind.closes.contains(number) || number == Kind.chdir || number == Kind.fchdir
                    || (self.looks && Kind.looks.contains(number)) {
                    self.opens[e.thread] = Open(number: number, a1: e.arg1, a2: e.arg2, a3: e.arg3, a4: e.arg4)
                }
            } else if end {
                let pid = Int32(truncatingIfNeeded: e.arg4)
                self.threadPID[e.thread] = pid
                guard self.members.contains(pid) else { return }
                self.kernelEventsOfTree += 1
                if number == Kind.posixSpawn { self.spawning.remove(e.thread) }
                guard let call = self.opens[e.thread], call.number == number else { return }
                self.opens[e.thread] = nil
                if Kind.closes.contains(number) {
                    if e.arg1 == 0 { self.fds[pid]?[call.a1] = nil }
                } else if number == Kind.chdir {
                    if e.arg1 == 0 {
                        let (path, resolved) = self.resolve(call, pid: pid, ok: true, errno: 0)
                        self.cwd[pid] = resolved ? (path, true) : Tree.workingDirectory(pid).map { ($0, true) }
                    }
                } else if number == Kind.fchdir {
                    if e.arg1 == 0 { self.cwd[pid] = self.descriptorPath(pid: pid, fd: call.a1).map { ($0, true) } }
                } else if Kind.looks.contains(number) {
                    self.lookedAt(call, pid: pid, errno: e.arg1, at: e.timestamp)
                } else {
                    self.opened(call, pid: pid, errno: e.arg1, fd: e.arg2, at: e.timestamp)
                }
            }
        case Kind.fsrw where id == Kind.vfsLookup:
            guard self.opens[e.thread] != nil else { return }
            var bytes = start ? [] : (self.lookup[e.thread] ?? [])
            for (index, word) in [e.arg1, e.arg2, e.arg3, e.arg4].enumerated() where !(start && index == 0) {
                withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
            }
            if end {
                self.lookup[e.thread] = nil
                self.opens[e.thread]?.lookups.append(Array(bytes.prefix { $0 != 0 }))
            } else {
                self.lookup[e.thread] = bytes
            }
        case Kind.traceData where id == Kind.newThread:
            let child = Int32(truncatingIfNeeded: e.arg2)
            self.threadPID[e.arg1] = child
            // A process's first thread is made by the thread that forked it.
            guard !self.processes.contains(child) else { return }
            self.processes.insert(child)
            guard let parent = self.threadPID[e.thread], parent != child, self.members.contains(parent) else { return }
            self.members.insert(child)
            self.parents[child] = parent
            self.fds[child] = self.fds[parent] // a fork's descriptors are its parent's
            // A fork keeps the folder; posix_spawn may set another without a system call of its own.
            if let folder = self.cwd[parent] { self.cwd[child] = (folder.path, folder.sure && !self.spawning.contains(e.thread)) }
            self.emit("{\"kind\":\"fork\",\"at_ms\":\(self.clock.wall(e.timestamp)),\"pid\":\(child),\"ppid\":\(parent)}")
        case Kind.traceData where id == Kind.exec:
            let pid = Int32(truncatingIfNeeded: e.arg1)
            self.threadPID[e.thread] = pid
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let program = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
                ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
            if !self.members.contains(pid) {
                guard let program, let why = self.adoption(pid: pid, program: program) else { return }
                self.adopt(pid, why: why, at: e.timestamp)
            }
            if let path = Tree.workingDirectory(pid) { self.cwd[pid] = (path, true) }
            self.looked[pid] = nil // another program: its looks are its own
            var line = "{\"kind\":\"exec\",\"at_ms\":\(self.clock.wall(e.timestamp)),\"pid\":\(pid)"
            if let program { line += ",\"path\":\(Line.string(program))" }
            self.emit(line + "}")
        case Kind.bsdProc where id == Kind.exit:
            // The kernel reports this when a process ends, but also right after every exec (which
            // replaces the process's kernel structure, same pid) and at other moments of a forked
            // child, looking the same. So it only says the process may have ended: settle() looks
            // 50 ms later.
            guard let pid = self.threadPID[e.thread] else { return }
            if self.members.contains(pid) { self.exits[pid] = e.timestamp } else { self.processes.remove(pid) }
        case Kind.traceInfo where id == Kind.lost:
            self.emit("{\"kind\":\"lost\",\"at_ms\":\(self.clock.wall(e.timestamp))}")
        default:
            break
        }
    }

    // Why a process that doesn't descend from the root is followed all the same, or nil. The system
    // starts some of a run's processes for it (an app a test asks to be opened is launchd's child,
    // and nothing the system records ties it to who asked), so two things stand in for descent:
    // its program is in a folder the caller named as the run's own; or it is a service the system
    // holds an adopted program responsible for (its XPC services).
    private func adoption(pid: Int32, program: String) -> String? {
        guard !self.under.isEmpty else { return nil }
        let path = Tree.normal(program)
        if let folder = self.under.first(where: { path.hasPrefix($0 + "/") }) { return "program under \(folder)" }
        if !self.apps.isEmpty, let responsible = Responsibility.pid(for: pid), responsible != pid, self.apps.contains(responsible) {
            return "service of \(responsible)"
        }
        return nil
    }

    private mutating func adopt(_ pid: Int32, why: String, at: UInt64) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let parent = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? Int32(info.pbi_ppid) : 1
        self.members.insert(pid)
        self.processes.insert(pid)
        self.parents[pid] = parent
        if why.hasPrefix("program") { self.apps.insert(pid) }
        self.emit("{\"kind\":\"fork\",\"at_ms\":\(self.clock.wall(at)),\"pid\":\(pid),\"ppid\":\(parent),\"adopted\":\(Line.string(why))}")
    }

    // Decides the possible exits 50 ms (in the trace) old, or all of them at the end: a process that
    // is gone or a zombie has ended, at its last report; one still running had not.
    mutating func settle(all: Bool = false) {
        for (pid, at) in self.exits where all || self.latest &- at >= Tree.settleDelay {
            self.exits[pid] = nil
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != 5 /* SZOMB */ { continue }
            self.processes.remove(pid)
            guard self.members.remove(pid) != nil else { continue }
            self.parents[pid] = nil
            self.fds[pid] = nil
            self.cwd[pid] = nil
            self.looked[pid] = nil
            self.apps.remove(pid)
            self.emit("{\"kind\":\"exit\",\"at_ms\":\(self.clock.wall(at)),\"pid\":\(pid)}")
        }
    }

    private mutating func emit(_ line: String) {
        self.lines.append(contentsOf: line.utf8)
        self.lines.append(0x0A)
        self.written += 1
    }

    private mutating func opened(_ call: Open, pid: Int32, errno: UInt64, fd: UInt64, at: UInt64) {
        let ok = errno == 0
        let flags = Kind.flagsInArg2.contains(call.number) ? call.a2 : Kind.flagsInArg3.contains(call.number) ? call.a3 : call.a4
        let mode = ["r", "w", "rw", "rw"][Int(flags & 3)]
        var (path, resolved) = self.resolve(call, pid: pid, ok: ok, errno: errno)
        // A remainder after a relative symbolic link can't be joined from the trace; the open
        // descriptor names the file if it is still open and ends with exactly that remainder (a
        // descriptor already reused for another file won't).
        if ok, !resolved, !path.isEmpty, let open = Tree.livePath(pid: pid, fd: fd), let bytes = call.lookups.last,
           let text = String(validating: bytes, as: UTF8.self), !text.hasPrefix("/"), open.hasSuffix("/" + text) {
            (path, resolved) = (open, true)
        }
        guard ok || !path.isEmpty else { return } // a failed call that named nothing
        if ok, resolved { self.fds[pid, default: [:]][fd] = path }
        var line = "{\"kind\":\"open\",\"at_ms\":\(self.clock.wall(at)),\"pid\":\(pid),\"path\":\(Line.string(path)),\"mode\":\"\(mode)\""
        if !ok { line += ",\"ok\":false" }
        if !resolved { line += ",\"resolved\":false" }
        self.emit(line + "}")
    }

    // A file asked about and not opened: written the first time this process asks about it with
    // this outcome (provable takes a read set, so a repeat adds nothing; per process, since a
    // process belongs to one step of a run).
    private mutating func lookedAt(_ call: Open, pid: Int32, errno: UInt64, at: UInt64) {
        let ok = errno == 0
        let (path, resolved) = self.resolve(call, pid: pid, ok: ok, errno: errno)
        guard !path.isEmpty else { return }
        guard self.looked[pid, default: []].insert("\(ok ? 1 : 0)\(resolved ? 1 : 0)\(path)").inserted else { return }
        var line = "{\"kind\":\"look\",\"at_ms\":\(self.clock.wall(at)),\"pid\":\(pid),\"path\":\(Line.string(path))"
        if !ok { line += ",\"ok\":false" }
        if !resolved { line += ",\"resolved\":false" }
        self.emit(line + "}")
    }

    // The path the kernel looked up for the open, made absolute. The kernel reports one lookup: the
    // path as the call passed it or, when the path went through a symbolic link, only what it went
    // on with after the last link (the link's target and the rest of the path), without saying
    // which. Absolute, it is the file. The root's links (/var, /tmp, /etc) give "private/…". Any
    // other relative path is joined with the folder the call named (openat's descriptor, else the
    // working directory), which is right only if it was the path as passed; so it is taken only
    // when the disk agrees (below), and otherwise marked unresolved, never guessed.
    private func resolve(_ call: Open, pid: Int32, ok: Bool, errno: UInt64) -> (String, Bool) {
        guard let bytes = call.lookups.last, !bytes.isEmpty else { return ("", false) }
        guard let text = String(validating: bytes, as: UTF8.self) else { return (String(decoding: bytes, as: UTF8.self), false) }
        if text.hasPrefix("/") { return (Tree.normal(text), true) }
        if text.hasPrefix("private/") { return ("/" + text, true) }
        let atDescriptor = (Kind.flagsInArg3.contains(call.number) && call.number != 479) || Kind.looksAt.contains(call.number)
        let relativeToDescriptor = atDescriptor && call.a1 != Kind.atCurrentDirectory
        let folder: (path: String, sure: Bool)?
        if relativeToDescriptor {
            folder = self.descriptorPath(pid: pid, fd: call.a1).map { ($0, true) }
        } else {
            folder = self.cwd[pid] ?? Tree.workingDirectory(pid).map { ($0, true) }
        }
        guard let folder else { return (text, false) }
        let joined = Tree.normal(folder.path == "/" ? "/" + text : folder.path + "/" + text)
        // Unresolved, it is written as the kernel gave it: a joined path would name a file that
        // may not be the one.
        return Tree.agrees(joined, below: folder.path, ok: ok, errno: errno) && (ok || folder.sure) ? (joined, true) : (text, false)
    }

    // Whether the disk agrees that `path` (a relative path joined to `folder`) was the path as the
    // call passed it: no part of it between the folder and its last is a symbolic link (the kernel
    // would have gone on from one and reported something else), and the file is there for an open
    // that succeeded, or its folder is there without it for one that found nothing (ENOENT).
    private static func agrees(_ path: String, below folder: String, ok: Bool, errno: UInt64) -> Bool {
        var info = stat()
        var parent = (path as NSString).deletingLastPathComponent
        let leaf = lstat(path, &info) == 0
        guard ok ? leaf : (errno == UInt64(ENOENT) && !leaf) else { return false }
        while parent.count > folder.count, parent != "/" {
            guard lstat(parent, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return true
    }

    private func descriptorPath(pid: Int32, fd: UInt64) -> String? {
        self.fds[pid]?[fd] ?? Tree.livePath(pid: pid, fd: fd)
    }

    private static func livePath(pid: Int32, fd: UInt64) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, Int32(truncatingIfNeeded: fd), PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        return Tree.normal(withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return Tree.normal(withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }

    // /System/Volumes/Data/Users/x is /Users/x through a firmlink; name it as the processes do.
    private static func normal(_ path: String) -> String {
        let firmlinked = "/System/Volumes/Data/"
        return path.hasPrefix(firmlinked) ? String(path.dropFirst(firmlinked.count - 1)) : path
    }
}
