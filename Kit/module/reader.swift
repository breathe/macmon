import Cocoa
import Synchronization

// The lifecycle interface Module uses to drive its readers (from the main actor). Implementations
// must be safe to call from any thread.
nonisolated public protocol Reader_p: AnyObject, Sendable {
    var popup: Bool { get }
    var preview: Bool { get }
    var sleep: Bool { get }

    func setup()
    func read()
    func terminate()

    func start()
    func pause()
    func stop()

    func lock()
    func unlock()

    func initStoreValues(title: String)
    func setInterval(_ value: Int)
    func sleepMode(state: Bool)
}

nonisolated private enum ReaderStartAction {
    case readOnce, startAligned, startNormal(Repeater), resume(Repeater?)
}

nonisolated private enum ReaderIntervalAction {
    case realign(Repeater?), reset(Repeater?, restart: Bool)
}

// Base class for everything that samples the system.
//
// Threading: `read()` runs on a background queue (driven by the shared Repeater, or a one-off
// dispatch) and publishes its result with `callback(_:)`. The module's handler is always invoked on
// the main actor, so the value type `T` must be Sendable. All mutable state lives behind one mutex;
// calls into the Repeater happen outside it, because a Repeater reset can call straight back into
// `read()`.
nonisolated open class Reader<T: Codable & Sendable>: NSObject, @unchecked Sendable {
    private struct State {
        var value: T?
        var interval: Double?
        var defaultInterval: Int = 1
        var popup: Bool = false
        var preview: Bool = false
        var sleep: Bool = false
        var alignToSecondBoundary: Bool = false
        var alignOffset: TimeInterval = 0
        var locked: Bool = true
        var fastWhileViewed: Bool = false
        var initialized: Bool = false
        var active: Bool = false
        var repeatTask: Repeater?
        var alignGeneration: UInt = 0
}

    private let state = Mutex(State())
    private let module: ModuleType
    private let handler: @MainActor @Sendable (T?) -> Void

    public var log: NextLog { NextLog(category: self.name) }
    public var name: String {
        String(NSStringFromClass(type(of: self)).split(separator: ".").last ?? "unknown")
    }
    private var key: String { "\(self.module.stringValue)@\(self.name)" }

    public var value: T? {
        get { self.state.withLock { $0.value } }
        set { self.state.withLock { $0.value = newValue } }
    }
    public var interval: Double? {
        get { self.state.withLock { $0.interval } }
        set { self.state.withLock { $0.interval = newValue } }
    }
    public var defaultInterval: Int {
        get { self.state.withLock { $0.defaultInterval } }
        set { self.state.withLock { $0.defaultInterval = newValue } }
    }
    public var popup: Bool {
        get { self.state.withLock { $0.popup } }
        set { self.state.withLock { $0.popup = newValue } }
    }
    public var preview: Bool {
        get { self.state.withLock { $0.preview } }
        set { self.state.withLock { $0.preview = newValue } }
    }
    public var sleep: Bool {
        get { self.state.withLock { $0.sleep } }
        set { self.state.withLock { $0.sleep = newValue } }
    }
    public var alignToSecondBoundary: Bool {
        get { self.state.withLock { $0.alignToSecondBoundary } }
        set { self.state.withLock { $0.alignToSecondBoundary = newValue } }
    }
    public var alignOffset: TimeInterval {
        get { self.state.withLock { $0.alignOffset } }
        set { self.state.withLock { $0.alignOffset = newValue } }
    }
    public var active: Bool {
        self.state.withLock { $0.active }
    }
    // A reader that feeds a module's widget and its popup at a slower interval at rest (the CPU
    // load, the network speed): while the popup or settings view showing it is open (the module
    // unlocks the reader then), it reads every second, and goes back to its interval when they close.
    public var fastWhileViewed: Bool {
        get { self.state.withLock { $0.fastWhileViewed } }
        set { self.state.withLock { $0.fastWhileViewed = newValue } }
    }

    // The seconds between reads now: the interval, or 1 s while viewed (`fastWhileViewed`).
    private static func repeatSeconds(_ state: State) -> Int {
        let interval = max(Int(state.interval ?? Double(state.defaultInterval)), 1)
        return state.fastWhileViewed && !state.locked ? 1 : interval
    }

    public init(_ module: ModuleType, popup: Bool = false, preview: Bool = false, callback: @escaping @MainActor @Sendable (T?) -> Void = { _ in }) {
        self.module = module
        self.handler = callback
        super.init()
        self.state.withLock {
            $0.popup = popup
            $0.preview = preview
        }

        // Restore the last value so widgets show data right away. It's loaded before setup(), which
        // may use it (the Network reader recovers its totals), but only delivered once setup() has
        // said whether the reader is popup-only: those refresh within a second of opening, so a
        // restored value would only be stale. setup() may also adjust the restored value (e.g. clear
        // a rate that no longer applies); what it leaves in `value` is delivered.
        DB.shared.setup(T.self, self.key)
        self.value = DB.shared.findOne(T.self, key: self.key)
        self.setup()
        if !self.persists {
            self.value = nil
        } else if let restored = self.value {
            self.deliver(restored)
        }

        debug("Successfully initialize reader", log: self.log)
    }

    deinit {
        if self.persists, let value = self.state.withLock({ $0.value }) {
            DB.shared.insert(key: self.key, value: value)
        }
    }

    // Whether the latest value is saved for the next launch: not for popup-only readers.
    private var persists: Bool {
        self.state.withLock { !$0.popup && !$0.preview }
    }

    public func initStoreValues(title: String) {
        let defaultInterval = self.defaultInterval
        self.state.withLock {
            guard $0.interval == nil else { return }
            $0.interval = Double(Store.shared.int(key: "\(title)_updateInterval", defaultValue: defaultInterval))
        }
    }

    // Publishes a new value: remembers it, hands it to the module on the main actor, and records it as
    // the value to restore on next launch (written to disk at quit).
    public func callback(_ value: T?) {
        self.state.withLock { $0.value = value }
        guard let value else { return }
        self.deliver(value)
        if self.persists {
            DB.shared.insert(key: self.key, value: value)
        }
    }

    private func deliver(_ value: T?) {
        let handler = self.handler
        DispatchQueue.main.async { MainActor.assumeIsolated { handler(value) } }
    }

    open func read() {}
    open func setup() {}
    open func terminate() {}

    open func start() {
        let action: ReaderStartAction = self.state.withLock {
            if ($0.popup || $0.preview || $0.sleep) && $0.locked {
                return .readOnce
            }
            $0.active = true
            if $0.alignToSecondBoundary {
                return $0.repeatTask == nil ? .startAligned : .resume($0.repeatTask)
            }
            if !$0.initialized, $0.interval != nil {
                let repeater = $0.repeatTask ?? Repeater(seconds: Self.repeatSeconds($0)) { [weak self] in self?.read() }
                $0.repeatTask = repeater
                $0.initialized = true
                return .startNormal(repeater)
            }
            return .resume($0.repeatTask)
        }

        switch action {
        case .readOnce:
            DispatchQueue.global(qos: .utility).async { self.read() }
        case .startAligned:
            self.startAlignedRepeater()
        case .startNormal(let repeater):
            if !self.popup && !self.preview {
                debug("Set up update interval: \(Int(self.interval ?? 0)) sec", log: self.log)
            }
            DispatchQueue.global(qos: .utility).async { self.read() }
            repeater.start()
        case .resume(let repeater):
            repeater?.start()
        }
    }

    open func pause() {
        let repeater: Repeater? = self.state.withLock {
            $0.alignGeneration &+= 1
            $0.active = false
            return $0.repeatTask
        }
        repeater?.pause()
    }

    open func stop() {
        let repeater: Repeater? = self.state.withLock {
            $0.alignGeneration &+= 1
            $0.active = false
            $0.initialized = false
            defer { $0.repeatTask = nil }
            return $0.repeatTask
        }
        repeater?.pause()
    }

    public func setInterval(_ value: Int) {
        debug("Set update interval: \(value) sec", log: self.log)
        self.state.withLock { $0.interval = Double(value) }
        self.retime()
    }

    // Puts the repeater on the seconds `repeatSeconds` gives now.
    private func retime() {
        let (action, seconds): (ReaderIntervalAction, Int) = self.state.withLock {
            let seconds = Self.repeatSeconds($0)
            if $0.alignToSecondBoundary {
                $0.alignGeneration &+= 1
                defer { $0.repeatTask = nil }
                return (.realign($0.repeatTask), seconds)
            }
            return (.reset($0.repeatTask, restart: $0.active), seconds)
        }

        switch action {
        case .realign(let old):
            old?.pause()
            if self.active {
                self.startAlignedRepeater()
            }
        case .reset(let repeater, let restart):
            repeater?.reset(seconds: seconds, restart: restart)
        }
    }

    public func save(_ value: T) {
        DB.shared.insert(key: self.key, value: value, force: true)
    }

    private func delayToNextSecondBoundary() -> TimeInterval {
        let now = Date().addingTimeInterval(self.alignOffset)
        let fractional = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1.0)
        let baseDelay = (fractional == 0) ? 0.0 : (1.0 - fractional)
        return baseDelay + 0.005 // 5ms past the boundary
    }

    private func startAlignedRepeater() {
        let generation: UInt? = self.state.withLock {
            guard $0.interval != nil, $0.repeatTask == nil else { return nil }
            $0.alignGeneration &+= 1
            return $0.alignGeneration
        }
        guard let generation, self.interval != nil else { return }
        let interval = self.state.withLock { Self.repeatSeconds($0) }
        if !self.popup && !self.preview {
            debug("Set up update interval: \(Int(interval)) sec (aligned)", log: self.log)
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + self.delayToNextSecondBoundary()) { [weak self] in
            guard let self else { return }
            let repeater: Repeater? = self.state.withLock {
                guard $0.alignGeneration == generation, $0.repeatTask == nil else { return nil }
                // Aligned readers keep time (the clock), so they don't slow down to save power.
                let repeater = Repeater(seconds: Int(interval), backsOff: false) { [weak self] in self?.read() }
                $0.repeatTask = repeater
                return repeater
            }
            guard let repeater else { return }
            self.read()
            repeater.start()
        }
    }

    public func sleepMode(state: Bool) {
        let shouldPause: Bool? = self.state.withLock {
            guard state != $0.sleep else { return nil }
            $0.sleep = state
            return $0.locked
        }
        guard let shouldPause else { return }
        debug("Sleep mode: \(state ? "on" : "off")", log: self.log)

        if state {
            if shouldPause {
                self.pause()
            }
        } else {
            self.start()
        }
    }
}

nonisolated extension Reader: Reader_p {
    public func lock() {
        self.setLocked(true)
    }

    public func unlock() {
        self.setLocked(false)
    }

    private func setLocked(_ locked: Bool) {
        let retime = self.state.withLock { state -> Bool in
            let before = Self.repeatSeconds(state)
            state.locked = locked
            return state.fastWhileViewed && Self.repeatSeconds(state) != before
        }
        if retime { self.retime() }
    }
}
