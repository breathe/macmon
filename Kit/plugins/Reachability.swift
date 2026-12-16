import Foundation
import Network
import Synchronization

// Network reachability via NWPathMonitor. `reachable` / `unreachable` are called on a private queue
// whenever the network path changes (including the initial path after `start()`). `generation`
// goes up with each change, so readers can cache what they derive from the network setup.
nonisolated public final class Reachability: Sendable {
    private struct State {
        var isReachable = false
        var generation: UInt64 = 0
        var running = false
        var reachable: @Sendable () -> Void = {}
        var unreachable: @Sendable () -> Void = {}
    }

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.Reachability", qos: .utility)
    private let state = Mutex(State())

    public var isReachable: Bool { self.state.withLock { $0.isReachable } }
    public var generation: UInt64 { self.state.withLock { $0.generation } }
    public var reachable: @Sendable () -> Void {
        get { self.state.withLock { $0.reachable } }
        set { self.state.withLock { $0.reachable = newValue } }
    }
    public var unreachable: @Sendable () -> Void {
        get { self.state.withLock { $0.unreachable } }
        set { self.state.withLock { $0.unreachable = newValue } }
    }

    public init(start: Bool = false) {
        if start {
            self.start()
        }
    }

    deinit {
        self.monitor.cancel()
    }

    public func start() {
        let alreadyRunning = self.state.withLock { state in
            defer { state.running = true }
            return state.running
        }
        guard !alreadyRunning else { return }

        self.monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let isReachable = path.status == .satisfied
            let callback = self.state.withLock { state in
                state.isReachable = isReachable
                state.generation &+= 1
                return isReachable ? state.reachable : state.unreachable
            }
            callback()
        }
        self.monitor.start(queue: self.queue)
    }

    public func stop() {
        self.monitor.cancel()
    }
}
