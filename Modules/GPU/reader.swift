import Cocoa
import Kit
import Synchronization

// MARK: - Info

// Samples the Apple-silicon GPU: utilization and memory from the accelerator's PerformanceStatistics,
// and power, clocks, residency, throttling and frame rate from one IOReport subscription.
//
// All mutable state, including the IOReport subscription objects, lives behind `state`.
nonisolated internal final class InfoReader: Reader<GPUs>, @unchecked Sendable {
    private struct State {
        var service: io_service_t = 0
        var gpu: GPU_Info?
        var subscription: IOReportSubscriptionRef?
        var channels: CFMutableDictionary?
        var previous: (sample: CFDictionary, time: TimeInterval)?
        var frequencies: [Double] = [] // MHz for P1...Pn
        var anePopulated = false
    }

    private let state = Mutex(State())
    // Whether anything shows power, clocks, residency, throttling or frame rate. The IOReport
    // sample behind them costs about a percent of a core each second, while the menu-bar widgets
    // only need utilization, so the module turns it on only while a view or widget uses them.
    private let detailed = Atomic<Bool>(false)

    public func setDetailed(_ on: Bool) {
        self.detailed.store(on, ordering: .relaxed)
    }

    public override func setup() {
        self.state.withLock { state in
            guard let service = InfoReader.findGPU() else {
                error("Apple GPU accelerator not found", log: self.log)
                return
            }
            state.service = service

            var gpu = GPU_Info(id: "gpu0", type: GPU_types.integrated.rawValue, IOClass: InfoReader.ioClass(service), model: "Apple Graphics")
            if let model = InfoReader.property(service, "model") as? String {
                gpu.model = model.replacingOccurrences(of: "Apple ", with: "")
            }
            gpu.cores = (InfoReader.property(service, "gpu-core-count") as? NSNumber)?.intValue
            state.gpu = gpu

            state.frequencies = InfoReader.gpuFrequencies()
            if let (subscription, channels) = InfoReader.subscribe() {
                state.subscription = subscription
                state.channels = channels
            }
        }
    }

    public override func terminate() {
        self.state.withLock { state in
            if state.service != 0 {
                IOObjectRelease(state.service)
                state.service = 0
            }
        }
    }

    public override func read() {
        let value: GPUs? = self.state.withLock { state in
            guard state.service != 0, var gpu = state.gpu else { return nil }

            // Only the one property we need, not the accelerator's whole property dictionary.
            if let stats = InfoReader.property(state.service, "PerformanceStatistics") as? [String: Any] {
                gpu.utilization = InfoReader.percent(stats["Device Utilization %"])
                gpu.renderUtilization = InfoReader.percent(stats["Renderer Utilization %"])
                gpu.tilerUtilization = InfoReader.percent(stats["Tiler Utilization %"])
                gpu.memory = (stats["In use system memory"] as? NSNumber)?.doubleValue
                gpu.memoryAllocated = (stats["Alloc system memory"] as? NSNumber)?.doubleValue
                gpu.memoryLimit = Double(sysctlByName("iogpu.wired_limit_mb"))
            }
            gpu.thermalState = ProcessInfo.processInfo.thermalState.rawValue

            if !self.detailed.load(ordering: .relaxed) {
                // Start the next detailed run from a fresh sample, and show nothing stale.
                state.previous = nil
                gpu.power = nil; gpu.anePower = nil; gpu.frequency = nil; gpu.activeResidency = nil
                gpu.throttled = nil; gpu.powerTarget = nil; gpu.fps = nil
            } else if let subscription = state.subscription, let channels = state.channels,
               let sample = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue() {
                let now = ProcessInfo.processInfo.systemUptime
                if let previous = state.previous, now > previous.time,
                   let delta = IOReportCreateSamplesDelta(previous.sample, sample, nil)?.takeRetainedValue() {
                    InfoReader.apply(delta, elapsed: now - previous.time, frequencies: state.frequencies, anePopulated: &state.anePopulated, to: &gpu)
                }
                state.previous = (sample, now)
            }

            state.gpu = gpu
            return GPUs(list: [gpu])
        }
        if let value {
            self.callback(value)
        }
    }

    // MARK: IOReport

    private static func subscribe() -> (IOReportSubscriptionRef, CFMutableDictionary)? {
        let sources: [(String, String?)] = [
            ("Energy Model", nil),
            ("GPU Stats", "GPU Performance States"),
            ("GPU Stats", "CLTM-induced GPU Performance States"),
            ("GPU Stats", "PPM Target as % of Max GPU Power"),
            ("DCP", "swap"), ("DCP0", "swap"), ("DCPEXT0", "swap"), ("DCPEXT1", "swap"), ("DCPEXT2", "swap"), ("DCPEXT3", "swap")
        ]
        var merged: CFMutableDictionary?
        for (group, subgroup) in sources {
            guard let channels = IOReportCopyChannelsInGroup(group as CFString, subgroup as CFString?, 0, 0, 0)?.takeRetainedValue() else { continue }
            if let merged {
                IOReportMergeChannels(merged, channels, nil)
            } else {
                merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels)
            }
        }
        guard let merged, (merged as NSDictionary)["IOReportChannels"] != nil else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = IOReportCreateSubscription(nil, merged, &subscribed, 0, nil) else { return nil }
        subscribed?.release()
        return (subscription, merged)
    }

    private static func apply(_ delta: CFDictionary, elapsed: Double, frequencies: [Double], anePopulated: inout Bool, to gpu: inout GPU_Info) {
        guard let items = (delta as NSDictionary)["IOReportChannels"] as? NSArray else { return }
        var gpuEnergy: Double?
        var aneEnergy: Double = 0
        var frames: Int64 = 0
        var hasFrames = false

        for case let item as NSDictionary in items {
            let channel = item as CFDictionary
            let group = IOReportChannelGetGroup(channel)?.takeUnretainedValue() as String? ?? ""
            let name = IOReportChannelGetChannelName(channel)?.takeUnretainedValue() as String? ?? ""
            let subgroup = IOReportChannelGetSubGroup(channel)?.takeUnretainedValue() as String? ?? ""

            switch group {
            case "Energy Model":
                let unit = IOReportChannelGetUnitLabel(channel)?.takeUnretainedValue() as String? ?? ""
                let joules = InfoReader.joules(IOReportSimpleGetIntegerValue(channel, 0), unit: unit)
                if name == "GPU Energy" {
                    gpuEnergy = joules
                } else if name.hasPrefix("ANE") {
                    aneEnergy += joules
                }
            case "GPU Stats":
                let states = InfoReader.states(channel)
                if subgroup == "GPU Performance States" {
                    InfoReader.applyPerformanceStates(states, frequencies: frequencies, to: &gpu)
                } else if subgroup == "CLTM-induced GPU Performance States" {
                    let total = states.reduce(0) { $0 + $1.residency }
                    let limited = states.filter { $0.name != "NO_CLTM" }.reduce(0) { $0 + $1.residency }
                    gpu.throttled = total > 0 ? limited / total : nil
                } else if subgroup == "PPM Target as % of Max GPU Power" {
                    gpu.powerTarget = states.max { $0.residency < $1.residency }.flatMap { $0.residency > 0 ? $0.name : nil }
                }
            default:
                if group.hasPrefix("DCP"), subgroup == "swap" {
                    frames += IOReportSimpleGetIntegerValue(channel, 0)
                    hasFrames = true
                }
            }
        }

        gpu.power = gpuEnergy.map { $0 / elapsed }
        // Some Macs report the ANE channel but never update it; only show ANE power once it has moved.
        if aneEnergy > 0 { anePopulated = true }
        gpu.anePower = anePopulated ? aneEnergy / elapsed : nil
        gpu.fps = hasFrames && frames >= 0 ? Double(frames) / elapsed : nil
    }

    // GPUPH residencies: OFF, then P1...Pn, matched to the pmgr frequency table.
    private static func applyPerformanceStates(_ states: [(name: String, residency: Double)], frequencies: [Double], to gpu: inout GPU_Info) {
        let total = states.reduce(0) { $0 + $1.residency }
        guard total > 0 else { return }
        var active: Double = 0
        var weighted: Double = 0
        for (index, state) in states.enumerated() where state.name != "OFF" && state.residency > 0 {
            active += state.residency
            // P-state names are "P1"...; fall back to position if the name isn't parseable.
            let p = Int(state.name.dropFirst()) ?? index
            if p >= 1, p <= frequencies.count {
                weighted += state.residency * frequencies[p - 1]
            }
        }
        gpu.activeResidency = active / total
        gpu.frequency = active > 0 && weighted > 0 ? weighted / active : (active > 0 ? nil : 0)
        gpu.frequencyMax = frequencies.last
    }

    private static func states(_ channel: CFDictionary) -> [(name: String, residency: Double)] {
        let count = IOReportStateGetCount(channel)
        guard count > 0 else { return [] }
        return (0..<count).map { index in
            (IOReportStateGetNameForIndex(channel, index)?.takeUnretainedValue() as String? ?? "", Double(IOReportStateGetResidency(channel, index)))
        }
    }

    private static func joules(_ raw: Int64, unit: String) -> Double {
        switch unit.trimmingCharacters(in: .whitespaces).lowercased() {
        case "mj": return Double(raw) / 1e3
        case "uj", "µj": return Double(raw) / 1e6
        case "nj": return Double(raw) / 1e9
        case "pj": return Double(raw) / 1e12
        default: return Double(raw) / 1e9
        }
    }

    // MARK: IOKit

    private static func findGPU() -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOAcceleratorClassName), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        var candidate = IOIteratorNext(iterator)
        while candidate != 0 {
            if InfoReader.ioClass(candidate).lowercased().contains("agx") {
                return candidate // retained; released in terminate()
            }
            IOObjectRelease(candidate)
            candidate = IOIteratorNext(iterator)
        }
        return nil
    }

    private static func ioClass(_ service: io_service_t) -> String {
        var name = [CChar](repeating: 0, count: 128)
        IOObjectGetClass(service, &name)
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func percent(_ value: Any?) -> Double? {
        (value as? NSNumber).map { min(max($0.doubleValue, 0), 100) / 100 }
    }

    // GPU P-state clocks (MHz) from the power manager's "voltage-states9" table: pairs of
    // (frequency Hz, voltage); the first entry is the OFF state.
    private static func gpuFrequencies() -> [Double] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("pmgr"), &iterator) == kIOReturnSuccess else { return [] }
        defer { IOObjectRelease(iterator) }
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer { IOObjectRelease(entry); entry = IOIteratorNext(iterator) }
            guard let data = InfoReader.property(entry, "voltage-states9") as? Data, data.count >= 8 else { continue }
            let words = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            let hz = stride(from: 0, to: words.count - 1, by: 2).map { Double(words[$0]) }
            return hz.filter { $0 > 0 }.map { $0 / 1e6 }
        }
        return []
    }
}

// MARK: - Processes

nonisolated public final class ProcessReader: Reader<[TopProcess]>, @unchecked Sendable {
    internal struct Client {
        let pid: Int
        let name: String
        let gpuTime: UInt64
        let queues: Int
    }

    internal struct Usage {
        private var clients: [UInt64: Client] = [:]
        private(set) var timestamp: UInt64? = nil

        mutating func sample(_ clients: [UInt64: Client], at timestamp: UInt64, interval: Double) -> [TopProcess]? {
            guard let previousTimestamp = self.timestamp, timestamp > previousTimestamp,
                  Double(timestamp - previousTimestamp) / 1e9 <= max(interval, 1) * 3 else {
                self.clients = clients
                self.timestamp = timestamp
                return nil
            }
            let elapsed = timestamp - previousTimestamp
            guard elapsed >= 250_000_000 else { return nil }
            defer {
                self.clients = clients
                self.timestamp = timestamp
            }

            var processes: [Int: TopProcess] = [:]
            for (id, client) in clients {
                // Client and queue count changes or reset counters need a fresh baseline.
                guard let previous = self.clients[id], previous.pid == client.pid,
                      previous.queues == client.queues, client.gpuTime >= previous.gpuTime else { continue }
                let usage = Double(client.gpuTime - previous.gpuTime) / Double(elapsed) * 100
                if processes[client.pid] == nil {
                    processes[client.pid] = TopProcess(pid: client.pid, name: client.name, usage: 0)
                }
                processes[client.pid]?.usage += usage
            }

            return processes.values.sorted {
                $0.usage != $1.usage ? $0.usage > $1.usage : $0.pid < $1.pid
            }
        }
    }

    private let title: String = "GPU"
    // Guards the GPU-time baseline between samples.
    private let usage = Mutex(Usage())

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }

    public override func setup() {
        self.popup = true
        self.preview = true
        self.setInterval(Store.shared.int(key: "\(self.title)_updateTopInterval", defaultValue: 1))
    }

    public override func start() {
        let active = self.active
        super.start()
        if !active && self.active {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.read()
            }
        }
    }

    public override func pause() {
        super.pause()
        self.usage.withLock { $0 = Usage() }
    }

    public override func stop() {
        super.stop()
        self.usage.withLock { $0 = Usage() }
    }

    public override func read() {
        guard self.active else { return }
        let limit = self.numberOfProcesses
        guard limit > 0 else {
            self.usage.withLock { $0 = Usage() }
            self.callback([])
            return
        }
        guard let clients = Self.readClients() else { return }
        let interval = self.interval ?? 1
        let (processes, rebaselined): ([TopProcess]?, Bool) = self.usage.withLock { usage in
            let previous = usage.timestamp
            let result = usage.sample(clients, at: DispatchTime.now().uptimeNanoseconds, interval: interval)
            return (result, result == nil && usage.timestamp != previous)
        }
        guard let processes else {
            // First sample after a (re)start: take a second one shortly so the list fills quickly.
            if rebaselined {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.read()
                }
            }
            return
        }

        let top = Array(processes.prefix(limit))
        let memory = self.gpuMemory(for: top.map { Int32($0.pid) })
        self.callback(top.map { process in
            var process = process
            if let name = Self.processName(process.pid) {
                process.name = name
            }
            process.memory = memory[Int32(process.pid)].map { Double($0) }
            return process
        })
    }
    
    // Graphics memory per process from the kernel's ledgers (cheap, no root needed).
    private func gpuMemory(for pids: [Int32]) -> [Int32: UInt64] {
        Dictionary(uniqueKeysWithValues: pids.compactMap { pid in ProcessLedger.graphics(pid: pid).map { (pid, $0.total) } })
    }
    
    // The executable name from the process path; the UI shows app names and icons from the PID.
    private static func processName(_ pid: Int) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid_t(pid), &buffer, UInt32(buffer.count))
        guard length > 0, let path = String(bytes: buffer.prefix(Int(length)), encoding: .utf8) else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    internal static func readClients() -> [UInt64: Client]? {
        var iterator: io_iterator_t = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOAcceleratorClassName), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }

        var clients: [UInt64: Client] = [:]
        var accelerator = IOIteratorNext(iterator)
        while accelerator != 0 {
            let service = accelerator
            defer { IOObjectRelease(service) }
            var children: io_iterator_t = io_iterator_t()
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == kIOReturnSuccess else { return nil }
            defer { IOObjectRelease(children) }

            var child = IOIteratorNext(children)
            while child != 0 {
                var properties: Unmanaged<CFMutableDictionary>?
                var id: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(child, &id) == kIOReturnSuccess,
                   IORegistryEntryCreateCFProperties(child, &properties, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                   let properties = properties?.takeRetainedValue() as? [String: Any], let client = Self.parseClient(properties) {
                    clients[id] = client
                }
                IOObjectRelease(child)
                child = IOIteratorNext(children)
            }
            guard IOIteratorIsValid(children) != 0 else { return nil }
            accelerator = IOIteratorNext(iterator)
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return clients
    }

    internal static func parseClient(_ properties: [String: Any]) -> Client? {
        guard let creator = properties["IOUserClientCreator"] as? String, creator.hasPrefix("pid "),
              let queues = properties["AppUsage"] as? [[String: Any]] else { return nil }
        let parts = creator.dropFirst(4).split(separator: ",", maxSplits: 1)
        guard let first = parts.first, let pid = Int(first.trimmingCharacters(in: .whitespaces)), pid > 0 else { return nil }
        let times = queues.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
        guard !times.isEmpty else { return nil }

        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "\(pid)"
        return Client(pid: pid, name: name, gpuTime: times.reduce(0, +), queues: times.count)
    }
}

// Processes holding Neural Engine memory, from the kernel ledger (every process, no root). Only
// while the popup is open; most of the time nothing is listed, since apps hold it while they run
// a model. `usage` is bytes.
nonisolated public final class NeuralEngineReader: Reader<[TopProcess]>, @unchecked Sendable {
    // @unchecked Sendable: no state of its own.
    private static let limit = 5
    
    public override func setup() {
        self.popup = true
        self.setInterval(2)
    }
    
    public override func read() {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return }
        let users = pids.prefix(Int(count)).compactMap { pid -> (pid: Int32, bytes: UInt64)? in
            guard let sample = ProcessLedger.sample(pid: pid), sample.neural > 0 else { return nil }
            return (pid, sample.neural)
        }
        self.callback(users.sorted { $0.bytes > $1.bytes }.prefix(NeuralEngineReader.limit).map {
            TopProcess(pid: Int($0.pid), name: ProcessLedger.name($0.pid), usage: Double($0.bytes))
        })
    }
}
