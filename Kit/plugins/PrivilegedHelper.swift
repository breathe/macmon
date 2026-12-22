import Foundation
import Synchronization

// Read-only queries to the privileged helper, for readers running on background queues. The app
// assumes the helper is installed (first-run setup registers it); when it isn't reachable these
// return nil and the caller shows that state instead of data.
nonisolated public final class PrivilegedHelper: Sendable {
    public static let shared = PrivilegedHelper()

    private static let machService = "net.breatheoften.macstats.SMC.Helper"
    // NSXPCConnection is thread-safe; the Mutex only guards creating and dropping it.
    private let connection = Mutex<NSXPCConnection?>(nil)
    private let dropHandler = Mutex<(@Sendable () -> Void)?>(nil)

    // Resource usage of every process, including root's and other users'.
    public func processStats() -> [ProcessStats]? {
        self.call(within: 5) { proxy, reply in proxy.processStats(completion: reply) }
            .flatMap { PrivilegedHelper.decode([ProcessStats].self, $0, request: "processStats") }
    }

    // Bytes received and sent per process (cumulative, only growing), including system processes.
    public func networkStats() -> [NetworkProcessStats]? {
        self.call(within: 5) { proxy, reply in proxy.networkStats(completion: reply) }
            .flatMap { PrivilegedHelper.decode([NetworkProcessStats].self, $0, request: "networkStats") }
    }

    // File I/O per process and file over the next `seconds` (at most 30), from a kernel trace.
    // Blocks for the whole trace.
    public func traceFileIO(seconds: Double) -> FileIOTrace? {
        self.call(within: min(seconds, 30) + 10) { proxy, reply in proxy.traceFileIO(seconds: seconds, completion: reply) }
            .flatMap { PrivilegedHelper.decode(FileIOTrace.self, $0, request: "traceFileIO") }
    }
    

    // A watch of process `root` and its descendants, written to `output` as JSON lines
    // (SMC/Helper/watch.swift). nil when the helper didn't answer; .some(nil) once it is watching;
    // .some(why) when it can't. The watch belongs to this process's connection to the helper and
    // ends when it closes, so `onDrop` is told if the connection goes.
    public func watch(root: Int32, under: [String] = [], looks: Bool = false, output: FileHandle, within seconds: Double = 15) -> String?? {
        self.ask(within: seconds) { (helper, reply: @escaping @Sendable (String??) -> Void) in
            helper.watch(root: root, under: under, looks: looks, output: output) { why in reply(.some(why)) }
        }
    }

    public func renewWatch(within seconds: Double = 2) -> Bool? {
        self.ask(within: seconds) { (helper, reply: @escaping @Sendable (Bool?) -> Void) in helper.renewWatch { reply($0) } }
    }

    // Replies once the watch's last line is written.
    public func stopWatching(within seconds: Double = 10) -> Bool? {
        self.ask(within: seconds) { (helper, reply: @escaping @Sendable (Bool?) -> Void) in helper.stopWatching { reply($0) } }
    }

    // Called once when the connection to the helper is dropped (it died, or a call timed out).
    public func onDrop(_ handler: @escaping @Sendable () -> Void) {
        self.dropHandler.withLock { $0 = handler }
    }

    // The running helper's version (CFBundleShortVersionString). A healthy helper answers in
    // milliseconds, its first start on demand in well under a second.
    public func version(within seconds: Double = 2) -> String? {
        self.ask(within: seconds) { (helper, reply: @escaping @Sendable (String?) -> Void) in helper.version { reply($0) } }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data, request: String) -> T? {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            error_msg("privileged helper \(request): undecodable reply (\(data.count) bytes): \(error)")
            return nil
        }
    }
    
    // Makes one request and blocks the calling (background) thread until the helper replies, at
    // most `seconds`: a helper launchd can't start never replies, and nothing may wait on it forever.
    private func call(within seconds: Double, _ request: (HelperProtocol, @escaping @Sendable (Data?) -> Void) -> Void) -> Data? {
        let reply = self.ask(within: seconds, request)
        if reply == nil { error_msg("privileged helper: no reply") }
        return reply
    }

    private func ask<T: Sendable>(within seconds: Double, _ request: (HelperProtocol, @escaping @Sendable (T?) -> Void) -> Void) -> T? {
        guard let connection = self.currentConnection() else { return nil }
        let result = ReplyBox<T>()
        let done = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
            error_msg("privileged helper request failed: \(error.localizedDescription)")
            self?.dropConnection()
            done.signal()
        }
        guard let helper = proxy as? HelperProtocol else { return nil }
        request(helper) { value in
            result.set(value)
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success else {
            error_msg("privileged helper: no reply within \(seconds) s")
            self.dropConnection()
            return nil
        }
        return result.get()
    }

    private func currentConnection() -> NSXPCConnection? {
        self.connection.withLock { connection in
            if let existing = connection { return existing }
            let created = NSXPCConnection(machServiceName: PrivilegedHelper.machService, options: .privileged)
            created.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
            created.invalidationHandler = { [weak self] in self?.dropConnection() }
            created.interruptionHandler = { [weak self] in self?.dropConnection() }
            created.resume()
            connection = created
            return created
        }
    }

    private func dropConnection() {
        let old = self.connection.withLock { connection in
            defer { connection = nil }
            return connection
        }
        old?.invalidationHandler = nil
        old?.interruptionHandler = nil
        old?.invalidate()
        if old != nil, let handler = self.dropHandler.withLock({ $0 }) { handler() }
    }
}

nonisolated private final class ReplyBox<T: Sendable>: Sendable {
    private let value = Mutex<T?>(nil)
    func set(_ value: T?) { self.value.withLock { $0 = value } }
    func get() -> T? { self.value.withLock { $0 } }
}

// Turns cumulative per-process counters into per-interval changes. Each process reader owns one;
// reset it when the reader pauses so a stale baseline isn't used. The source is the kernel ledger
// (CPU time and memory, no root needed) or the privileged helper (also disk I/O and energy).
nonisolated public final class ProcessStatsSampler: Sendable {
    public enum Source: Sendable {
        case ledger
        case helper
    }

    public enum Result: Sendable {
        case unavailable                       // the helper didn't answer
        case baseline                          // first sample since start/reset; no rates yet
        case changes(elapsed: Double, [Change]) // seconds since the previous sample
    }
    
    public struct Change: Sendable {
        public let current: ProcessStats
        public let previous: ProcessStats
    }
    
    private let state = Mutex<(stats: [Int32: ProcessStats], at: UInt64)?>(nil)
    private let source: Source
    
    public init(source: Source) {
        self.source = source
    }
    
    public func reset() {
        self.state.withLock { $0 = nil }
    }
    
    public func sample() -> Result {
        let stats: [ProcessStats]?
        switch self.source {
        case .ledger: stats = ProcessLedger.processStats()
        case .helper: stats = PrivilegedHelper.shared.processStats()
        }
        guard let stats else { return .unavailable }
        let now = DispatchTime.now().uptimeNanoseconds
        let byPID = Dictionary(stats.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return self.state.withLock { state in
            defer { state = (byPID, now) }
            guard let previous = state, now > previous.at else { return .baseline }
            // New processes and PID reuse (counters went backwards) wait for the next sample.
            let changes = stats.compactMap { current -> Change? in
                guard let before = previous.stats[current.pid], current.cpuTime >= before.cpuTime else { return nil }
                return Change(current: current, previous: before)
            }
            return .changes(elapsed: Double(now - previous.at) / 1e9, changes)
        }
    }
}
