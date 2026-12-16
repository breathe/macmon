import Foundation
import Synchronization

// Per-process network byte counters from the private NetworkStatistics framework (what `nettop`
// uses), looked up at runtime. The helper runs as root so it can see every process's connections.
//
// The framework reports cumulative bytes per connection ("source"). To give each process a total
// that only grows, bytes from connections that close are folded into the process's `closed` total.
// All state is confined to `queue`, where the framework also delivers its callbacks.
final class NetworkStatisticsMonitor {
    private typealias Manager = OpaquePointer
    private typealias Source = OpaquePointer
    private typealias SourceAdded = @convention(block) (Source?, UnsafeMutableRawPointer?) -> Void
    private typealias DictionaryCallback = @convention(block) (CFDictionary?) -> Void
    private typealias Callback = @convention(block) () -> Void
    // The framework keeps every block it is given, so all block parameters are @escaping.
    private typealias CreateFunction = @convention(c) (CFAllocator?, DispatchQueue, @escaping SourceAdded) -> Manager?
    private typealias ManagerFunction = @convention(c) (Manager) -> Int32
    private typealias SetDictionaryCallback = @convention(c) (Source, @escaping DictionaryCallback) -> Void
    private typealias SetCallback = @convention(c) (Source, @escaping Callback) -> Void
    private typealias QueryFunction = @convention(c) (Manager, @escaping Callback) -> Void
    private typealias DestroyFunction = @convention(c) (Manager) -> Void

    private struct Connection {
        var pid: Int32 = 0
        var name: String = ""
        var rx: UInt64 = 0
        var tx: UInt64 = 0
    }

    private struct Totals {
        var name: String = ""
        var rx: UInt64 = 0
        var tx: UInt64 = 0
    }

    private let queue = DispatchQueue(label: "net.breatheoften.macstats.SMC.Helper.nstat")
    private var manager: Manager?
    private var connections: [UInt: Connection] = [:] // keyed by source pointer
    private var closed: [Int32: Totals] = [:]

    private let setDescription: SetDictionaryCallback
    private let setCounts: SetDictionaryCallback
    private let setRemoved: SetCallback
    private let queryCounts: QueryFunction
    private let queryDescriptions: QueryFunction
    private let destroy: DestroyFunction?
    private let keyPID: CFString
    private let keyName: CFString
    private let keyRx: CFString
    private let keyTx: CFString

    init?() {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_NOW),
              let create = NetworkStatisticsMonitor.function(framework, "NStatManagerCreate", CreateFunction.self),
              let addTCP = NetworkStatisticsMonitor.function(framework, "NStatManagerAddAllTCP", ManagerFunction.self),
              let addUDP = NetworkStatisticsMonitor.function(framework, "NStatManagerAddAllUDP", ManagerFunction.self),
              let setDescription = NetworkStatisticsMonitor.function(framework, "NStatSourceSetDescriptionBlock", SetDictionaryCallback.self),
              let setCounts = NetworkStatisticsMonitor.function(framework, "NStatSourceSetCountsBlock", SetDictionaryCallback.self),
              let setRemoved = NetworkStatisticsMonitor.function(framework, "NStatSourceSetRemovedBlock", SetCallback.self),
              let queryCounts = NetworkStatisticsMonitor.function(framework, "NStatManagerQueryAllSources", QueryFunction.self),
              let queryDescriptions = NetworkStatisticsMonitor.function(framework, "NStatManagerQueryAllSourcesDescriptions", QueryFunction.self),
              let keyPID = NetworkStatisticsMonitor.key(framework, "kNStatSrcKeyPID"),
              let keyName = NetworkStatisticsMonitor.key(framework, "kNStatSrcKeyProcessName"),
              let keyRx = NetworkStatisticsMonitor.key(framework, "kNStatSrcKeyRxBytes"),
              let keyTx = NetworkStatisticsMonitor.key(framework, "kNStatSrcKeyTxBytes") else {
            NSLog("NetworkStatistics framework unavailable")
            return nil
        }
        self.setDescription = setDescription
        self.setCounts = setCounts
        self.setRemoved = setRemoved
        self.queryCounts = queryCounts
        self.queryDescriptions = queryDescriptions
        self.destroy = NetworkStatisticsMonitor.function(framework, "NStatManagerDestroy", DestroyFunction.self)
        self.keyPID = keyPID
        self.keyName = keyName
        self.keyRx = keyRx
        self.keyTx = keyTx

        let added: SourceAdded = { [weak self] source, _ in
            guard let self, let source else { return }
            self.track(source)
        }
        guard let manager = create(kCFAllocatorDefault, self.queue, added) else { return nil }
        self.manager = manager
        _ = addTCP(manager)
        _ = addUDP(manager)
    }

    // Cumulative bytes received/sent per process since the monitor started watching it.
    func snapshot(timeout: TimeInterval = 2) -> [NetworkProcessStats]? {
        guard let manager = self.manager else { return nil }
        let done = DispatchSemaphore(value: 0)
        // Descriptions name new connections; counts update all of them. Both callbacks run on `queue`.
        self.queryDescriptions(manager) { done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        self.queryCounts(manager) { done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }

        return self.queue.sync {
            var totals = self.closed
            for connection in self.connections.values where connection.pid > 0 {
                totals[connection.pid, default: Totals()].rx += connection.rx
                totals[connection.pid, default: Totals()].tx += connection.tx
                if !connection.name.isEmpty { totals[connection.pid]?.name = connection.name }
            }
            return totals.map { pid, total in NetworkProcessStats(pid: pid, name: total.name, received: total.rx, sent: total.tx) }
        }
    }

    // Unsubscribes from every connection and forgets the totals. False when the framework has no
    // destroy call, in which case the monitor has to keep running.
    func stop() -> Bool {
        guard let destroy = self.destroy else { return false }
        self.queue.sync {
            if let manager = self.manager { destroy(manager) }
            self.manager = nil
            self.connections.removeAll()
            self.closed.removeAll()
        }
        return true
    }

    // MARK: - on `queue`

    private func track(_ source: Source) {
        let key = UInt(bitPattern: UnsafeRawPointer(source))
        self.connections[key] = Connection()
        self.setDescription(source) { [weak self] description in
            guard let self, let description = description as? [String: Any] else { return }
            if let pid = description[self.keyPID as String] as? Int32 { self.connections[key]?.pid = pid }
            if let name = description[self.keyName as String] as? String { self.connections[key]?.name = name }
        }
        self.setCounts(source) { [weak self] counts in
            guard let self, let counts = counts as? [String: Any] else { return }
            if let rx = (counts[self.keyRx as String] as? NSNumber)?.uint64Value { self.connections[key]?.rx = rx }
            if let tx = (counts[self.keyTx as String] as? NSNumber)?.uint64Value { self.connections[key]?.tx = tx }
        }
        self.setRemoved(source) { [weak self] in
            guard let self, let connection = self.connections.removeValue(forKey: key), connection.pid > 0 else { return }
            self.closed[connection.pid, default: Totals()].rx += connection.rx
            self.closed[connection.pid, default: Totals()].tx += connection.tx
            if !connection.name.isEmpty { self.closed[connection.pid]?.name = connection.name }
        }
    }

    private static func function<T>(_ framework: UnsafeMutableRawPointer, _ name: String, _ type: T.Type) -> T? {
        dlsym(framework, name).map { unsafeBitCast($0, to: type) }
    }

    private static func key(_ framework: UnsafeMutableRawPointer, _ name: String) -> CFString? {
        dlsym(framework, name)?.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue()
    }
}

// Runs the monitor only while someone asks for network statistics: it starts on the first request
// and stops after a minute without one. While it runs, the framework tells the helper about every
// connection on the system, which kept the helper at about 0.9% of a core all day after a single
// popup had opened, and its totals for closed connections only grew.
final class NetworkStatisticsService: Sendable {
    private struct State {
        var monitor: NetworkStatisticsMonitor?
        var lastUse: UInt64 = 0   // uptime ns of the last request
        var watching = false      // an idle check is scheduled
    }

    private static let idle: UInt64 = 60_000_000_000
    private let state = Mutex(State())

    func snapshot() -> [NetworkProcessStats]? {
        let (result, startWatching) = self.state.withLock { state -> ([NetworkProcessStats]?, Bool) in
            if state.monitor == nil { state.monitor = NetworkStatisticsMonitor() }
            state.lastUse = DispatchTime.now().uptimeNanoseconds
            let start = !state.watching && state.monitor != nil
            if start { state.watching = true }
            return (state.monitor?.snapshot(), start)
        }
        if startWatching { self.scheduleIdleCheck() }
        return result
    }

    private func scheduleIdleCheck() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            let again = self.state.withLock { state -> Bool in
                guard let monitor = state.monitor else { state.watching = false; return false }
                if DispatchTime.now().uptimeNanoseconds &- state.lastUse < NetworkStatisticsService.idle { return true }
                if monitor.stop() { state.monitor = nil }
                state.watching = false
                return false
            }
            if again { self.scheduleIdleCheck() }
        }
    }
}
