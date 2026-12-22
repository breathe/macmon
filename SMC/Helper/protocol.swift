import Foundation

// XPC interface of the privileged helper (a root launchd daemon registered with SMAppService).
// Only processes signed by the same team as the helper can connect.
@objc nonisolated public protocol HelperProtocol {
    // Every call is read-only.
    func version(completion: @escaping (String) -> Void)
    
    // Read-only: resource usage of every process, JSON-encoded [ProcessStats]. Needs root to see
    // processes owned by root and other users (kernel_task, WindowServer, daemons).
    func processStats(completion: @escaping @Sendable (Data?) -> Void)
    
    // Read-only: bytes received and sent per process, JSON-encoded [NetworkProcessStats]. Totals
    // only grow (closed connections are kept) and start when the helper first sees the process.
    // The helper watches connections only while asked: a minute without a request stops it, and
    // the next request starts the totals again from zero.
    func networkStats(completion: @escaping @Sendable (Data?) -> Void)

    // Read-only: traces file I/O for `seconds` (at most 30) through the kernel's trace buffer and
    // returns a JSON-encoded FileIOTrace. Tracing is switched off before the reply; if another tool
    // holds the trace buffer the status says "busy" and nothing is changed.
    func traceFileIO(seconds: Double, completion: @escaping @Sendable (Data?) -> Void)

    // Read-only: follows process `root` and everything descended from it through the kernel's
    // trace, writing what they do (forks, execs, exits, opens) to `output`, a file the caller
    // opened, as JSON lines (provable's observer format; SMC/Helper/watch.swift). Replies once the
    // first line is written: nil, or why it can't watch. The watch lasts while this connection
    // holds it: until `stopWatching`, the connection closes, or an hour passes without
    // `renewWatch`. It always switches kernel tracing off before its last line.
    // `under`: folders (at most 16) whose programs are followed too, however they were started (an
    // app a test opens is launchd's child, not the run's), with the services the system holds those
    // programs responsible for. `looks`: also a `look` line for each file asked about and not
    // opened (stat, access, readlink, getattrlist and their `*at` forms), once per process for the
    // same path and outcome.
    func watch(root: Int32, under: [String], looks: Bool, output: FileHandle, completion: @escaping @Sendable (String?) -> Void)
    // Moves this connection's watch's backstop to an hour from now; false when it has none.
    func renewWatch(completion: @escaping @Sendable (Bool) -> Void)
    // Ends this connection's watch; replies once its last line is written (false: no watch).
    func stopWatching(completion: @escaping @Sendable (Bool) -> Void)
}

nonisolated public struct FileIOTrace: Codable, Sendable {
    public let status: String               // "ok", or why there is no trace ("busy: ...")
    public let duration: Double             // seconds traced
    public let events: Int                  // kernel events decoded
    public let lost: Bool                   // the buffer overflowed: totals are a lower bound
    public let tookOverBackgroundTrace: Bool // tailspin's always-on buffer was paused for the trace
    public let helperCPU: Double            // seconds of CPU the helper spent tracing
    public let files: [FileIOEntry]         // the busiest (process, file) pairs, most bytes first
}

// I/O by one process on one file during the trace. `read`/`written` are what the process asked
// for in read/write calls (page-cache hits included); `disk*` is block I/O that reached the device.
nonisolated public struct FileIOEntry: Codable, Sendable {
    public let pid: Int32                   // -1 when the issuing process is unknown
    public var process: String
    public let path: String
    public var read: UInt64 = 0             // bytes
    public var written: UInt64 = 0          // bytes
    public var calls: UInt64 = 0
    public var callTime: UInt64 = 0         // ns spent in those calls
    public var diskRead: UInt64 = 0         // bytes
    public var diskWritten: UInt64 = 0      // bytes
    public var diskOps: UInt64 = 0
    public var diskTime: UInt64 = 0         // ns from issue to completion

    public init(pid: Int32, process: String, path: String) {
        self.pid = pid
        self.process = process
        self.path = path
    }
}

nonisolated public struct NetworkProcessStats: Codable, Sendable {
    public let pid: Int32
    public let name: String
    public let received: UInt64 // bytes
    public let sent: UInt64     // bytes
    
    public init(pid: Int32, name: String, received: UInt64, sent: UInt64) {
        self.pid = pid
        self.name = name
        self.received = received
        self.sent = sent
    }
}

// Cumulative counters since the process started (except `memory`, which is current). Readers turn
// counters into rates by comparing two samples.
nonisolated public struct ProcessStats: Codable, Sendable {
    public let pid: Int32
    public let name: String
    public let cpuTime: UInt64     // ns of user + system CPU time
    public let memory: UInt64      // bytes, physical footprint (what Activity Monitor calls Memory)
    public let diskRead: UInt64    // bytes read from disk
    public let diskWritten: UInt64 // bytes written to disk
    public let energy: UInt64      // nJ, energy attributed to the process
    
    public init(pid: Int32, name: String, cpuTime: UInt64, memory: UInt64, diskRead: UInt64, diskWritten: UInt64, energy: UInt64) {
        self.pid = pid
        self.name = name
        self.cpuTime = cpuTime
        self.memory = memory
        self.diskRead = diskRead
        self.diskWritten = diskWritten
        self.energy = energy
    }
}
