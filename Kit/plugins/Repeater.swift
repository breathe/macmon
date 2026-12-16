import Foundation

// fork: every Repeater is driven by one shared 1 Hz timer aligned to wall-clock seconds instead of
// owning its own DispatchSourceTimer, so the app wakes once per second rather than once per reader.
// The shared timer is cancelled while no repeater is running (e.g. all readers paused while the
// display sleeps), so an idle app makes no timer wakeups at all.
// In Low Power Mode or under serious thermal pressure every repeater runs at half its rate, and at
// a quarter when thermal pressure is critical, except those that must keep time (`backsOff` false).
// All hub state is confined to `queue`.
nonisolated internal final class RepeaterHub: @unchecked Sendable {
    static let shared = RepeaterHub()

    // Mutable fields are only touched on the hub's queue.
    final class Entry: @unchecked Sendable {
        var interval: Int
        var due: TimeInterval // uptime at which the entry fires next
        var running: Bool = false
        var busy: Bool = false
        let backsOff: Bool
        let queue = DispatchQueue(label: "net.breatheoften.macstats.Repeater", qos: .utility)
        let callback: @Sendable () -> Void

        init(interval: Int, backsOff: Bool, callback: @escaping @Sendable () -> Void) {
            self.interval = max(interval, 1)
            self.backsOff = backsOff
            self.due = RepeaterHub.now + Double(self.interval)
            self.callback = callback
        }
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private let queue = DispatchQueue(label: "net.breatheoften.macstats.RepeaterHub", qos: .utility)
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var timer: DispatchSourceTimer?
    private var slowdown = 1
    private var observers: [NSObjectProtocol] = []

    init() {
        // The hub is a singleton: observers go through `shared` rather than capturing `self` in init.
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                RepeaterHub.shared.refreshSlowdown()
            })
        }
        DispatchQueue.global(qos: .utility).async { RepeaterHub.shared.refreshSlowdown() }
    }

    private func refreshSlowdown() {
        self.queue.async { self.updateSlowdown() }
    }

    // How much to stretch intervals for the current power and thermal state.
    static func slowdown(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Int {
        switch thermal {
        case .critical: return 4
        case .serious: return 2
        default: return lowPower ? 2 : 1
        }
    }

    private func updateSlowdown() {
        let process = ProcessInfo.processInfo
        let slowdown = RepeaterHub.slowdown(lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState)
        guard slowdown != self.slowdown else { return }
        info("sampling \(slowdown == 1 ? "back to normal" : "slowed \(slowdown)x") (low power: \(process.isLowPowerModeEnabled), thermal state: \(process.thermalState.rawValue))")
        self.slowdown = slowdown
    }

    func add(_ entry: Entry) {
        self.queue.sync { self.entries[ObjectIdentifier(entry)] = entry }
    }

    func remove(_ entry: Entry) {
        self.queue.async {
            self.entries[ObjectIdentifier(entry)] = nil
            self.updateTimer()
        }
    }

    func setRunning(_ entry: Entry, _ running: Bool) {
        self.queue.sync {
            guard entry.running != running else { return }
            entry.running = running
            self.updateTimer()
        }
    }

    func reschedule(_ entry: Entry, seconds: Int) {
        self.queue.sync {
            entry.running = false
            entry.interval = max(seconds, 1)
            entry.due = RepeaterHub.now + Double(entry.interval)
            self.updateTimer()
        }
    }

    private func updateTimer() {
        let needed = self.entries.values.contains(where: { $0.running })
        if needed && self.timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            // first tick just after the next wall-clock second; wall time keeps the alignment across sleep
            let fraction = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
            timer.schedule(wallDeadline: .now() + (1 - fraction) + 0.005, repeating: .seconds(1), leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        } else if !needed, let timer = self.timer {
            timer.cancel()
            self.timer = nil
        }
    }

    private func tick() {
        let now = RepeaterHub.now
        for entry in self.entries.values where entry.running && now + 0.5 >= entry.due {
            let interval = Double(entry.interval * (entry.backsOff ? self.slowdown : 1))
            entry.due += interval
            if entry.due <= now + 0.5 { // fell behind (paused or asleep): fire once, don't burst
                entry.due = now + interval
            }
            guard !entry.busy else { continue } // previous run still in progress: skip, like a serial timer
            entry.busy = true
            entry.queue.async {
                entry.callback()
                self.queue.async { entry.busy = false }
            }
        }
    }
}

nonisolated internal final class Repeater: Sendable {
    private let entry: RepeaterHub.Entry

    // `backsOff`: whether the interval stretches in Low Power Mode and under thermal pressure.
    internal init(seconds: Int, backsOff: Bool = true, callback: @escaping @Sendable () -> Void) {
        self.entry = RepeaterHub.Entry(interval: seconds, backsOff: backsOff, callback: callback)
        RepeaterHub.shared.add(self.entry)
    }

    deinit {
        RepeaterHub.shared.remove(self.entry)
    }

    internal func start() {
        RepeaterHub.shared.setRunning(self.entry, true)
    }

    internal func pause() {
        RepeaterHub.shared.setRunning(self.entry, false)
    }

    internal func reset(seconds: Int, restart: Bool = false) {
        RepeaterHub.shared.reschedule(self.entry, seconds: seconds)

        if restart {
            self.entry.callback()
            self.start()
        }
    }
}
