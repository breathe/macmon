import Cocoa
import Kit
import IOKit.ps
import Synchronization
import notify

// Battery and power adapter state from IOKit power sources and the AppleSmartBattery registry
// entry. Reads on the shared timer and whenever macOS posts a power-source change.
nonisolated internal final class UsageReader: Reader<Battery_Usage>, @unchecked Sendable {
    // @unchecked Sendable: mutable state is in `state`; `service` is set once.
    private struct State {
        var usage = Battery_Usage()
        var notifyToken: Int32?
    }
    private let state = Mutex(State())
    private let service: io_service_t = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.Battery.UsageReader")
    private let readLock = NSLock()
    
    public override func setup() {
        self.defaultInterval = 5
    }
    
    deinit {
        if let token = self.state.withLock({ $0.notifyToken }) {
            notify_cancel(token)
        }
        if self.service != 0 {
            IOObjectRelease(self.service)
        }
    }
    
    public override func start() {
        super.start()
        self.state.withLock { state in
            guard state.notifyToken == nil else { return }
            var token: Int32 = 0
            let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, self.queue) { [weak self] _ in
                guard let self, self.active else { return }
                self.read()
            }
            if status == NOTIFY_STATUS_OK { state.notifyToken = token }
        }
    }
    
    public override func stop() {
        super.stop()
        let token = self.state.withLock { state in
            defer { state.notifyToken = nil }
            return state.notifyToken
        }
        if let token { notify_cancel(token) }
    }
    
    public override func read() {
        self.readLock.lock()
        defer { self.readLock.unlock() }
        var usage = self.state.withLock { $0.usage }
        
        let psInfo = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let psList = IOPSCopyPowerSourcesList(psInfo).takeRetainedValue() as [CFTypeRef]
        
        if psList.isEmpty {
            return
        }
        
        let descriptions = psList.compactMap { IOPSGetPowerSourceDescription(psInfo, $0).takeUnretainedValue() as? [String: Any] }
        guard let list = descriptions.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) ?? descriptions.first else {
            return
        }
        
        usage.ups = nil
        if let ups = descriptions.first(where: { $0[kIOPSTypeKey] as? String == kIOPSUPSType }) {
            let state = ups[kIOPSPowerSourceStateKey] as? String ?? "AC Power"
            usage.ups = UPS_Usage(
                name: ups[kIOPSNameKey] as? String ?? "",
                powerSource: state,
                isBatteryPowered: state == "UPS Power",
                isCharged: ups[kIOPSIsChargedKey] as? Bool ?? false,
                isCharging: ups[kIOPSIsChargingKey] as? Bool ?? false,
                level: Double(ups[kIOPSCurrentCapacityKey] as? Int ?? 0) / 100,
            )
        }
        
        let powerSource = list[kIOPSPowerSourceStateKey] as? String
        let isCharging = self.getBoolValue("IsCharging" as CFString)
        let level = list[kIOPSCurrentCapacityKey] as? Int
        
        usage.powerSource = powerSource ?? "AC Power"
        usage.isBatteryPowered = usage.powerSource == "Battery Power"
        usage.isCharged = list[kIOPSIsChargedKey] as? Bool ?? false
        usage.isCharging = isCharging ?? false
        usage.optimizedChargingEngaged = list["Optimized Battery Charging Engaged"] as? Int == 1
        usage.level = Double(level ?? 0) / 100
        
        usage.timeToEmpty = list[kIOPSTimeToEmptyKey] as? Int ?? 0
        usage.timeToCharge = list[kIOPSTimeToFullChargeKey] as? Int ?? 0
        
        if usage.powerSource == "AC Power" {
            usage.timeOnACPower = Date()
        }
        
        let cycles = self.getIntValue("CycleCount" as CFString)
        usage.cycles = cycles ?? 0
        
        let batteryData = self.getDictValue("BatteryData" as CFString)
        
        usage.currentCapacity = self.getIntValue("AppleRawCurrentCapacity" as CFString) ?? batteryData?["RemainingCapacity"] as? Int ?? 0
        usage.designedCapacity = self.getIntValue("DesignCapacity" as CFString) ?? batteryData?["DesignCapacity"] as? Int ?? 1
        if usage.designedCapacity == 0 {
            usage.designedCapacity = 1
        }
        usage.maxCapacity = self.getIntValue("AppleRawMaxCapacity" as CFString)
            ?? self.getIntValue("NominalChargeCapacity" as CFString)
            ?? batteryData?["NominalChargeCapacity"] as? Int
            ?? batteryData?["FullChargeCapacity"] as? Int
            ?? 1
        if usage.maxCapacity == 0 {
            usage.maxCapacity = 1
        }
        usage.health = Int((Double(100 * usage.maxCapacity) / Double(usage.designedCapacity)).rounded(.toNearestOrEven))
        if usage.health > 100 {
            usage.health = 100
        }
        usage.available = list[kIOPSTypeKey] as? String == kIOPSInternalBatteryType &&
            (0...100).contains(level ?? -1) &&
            (powerSource == "AC Power" || powerSource == "Battery Power") &&
            isCharging != nil && (cycles ?? -1) >= 0
            
        usage.current = self.getIntValue("Amperage" as CFString) ?? 0
        usage.voltage = self.getVoltage() ?? 0
        usage.temperature = self.getTemperature()
        
        var ACwatts: Int = 0
        if let ACDetails = IOPSCopyExternalPowerAdapterDetails() {
            if let ACList = ACDetails.takeRetainedValue() as? [String: Any],
               let watts = ACList[kIOPSPowerAdapterWattsKey] as? Int {
                ACwatts = watts
            }
        }
        usage.ACwatts = ACwatts
        
        let calculatedPower = usage.voltage * (Double(usage.current) / 1000)
        usage.batteryPower = SMC.shared.getValue("PPBR") ?? calculatedPower
        usage.adapterPower = SMC.shared.getValue("PDTR") ?? 0
        usage.adapterVoltage = 0
        if !usage.isBatteryPowered, let adapterDetails = self.getAdapterDetails() {
            usage.adapterVoltage = Double(adapterDetails["AdapterVoltage"] as? Int ?? 0) / 1000
        }
        
        usage.chargingCurrent = 0
        usage.chargingVoltage = 0
        if let chargerData = self.getChargerData() {
            if !usage.isBatteryPowered {
                usage.chargingCurrent = chargerData["ChargingCurrent"] as? Int ?? 0
                usage.chargingVoltage = chargerData["ChargingVoltage"] as? Int ?? 0
            }
            
            if !usage.optimizedChargingEngaged && !usage.isBatteryPowered && !usage.isCharging && usage.level < 1,
               let notChargingReason = chargerData["NotChargingReason"] as? Int, notChargingReason != 0 {
                usage.optimizedChargingEngaged = true
            }
        }
        
        self.state.withLock { $0.usage = usage }
        self.callback(usage)
    }
    
    private func getBoolValue(_ forIdentifier: CFString) -> Bool? {
        if let value = IORegistryEntryCreateCFProperty(self.service, forIdentifier, kCFAllocatorDefault, 0) {
            return value.takeRetainedValue() as? Bool
        }
        return nil
    }
    
    private func getIntValue(_ identifier: CFString) -> Int? {
        if let value = IORegistryEntryCreateCFProperty(self.service, identifier, kCFAllocatorDefault, 0) {
            return value.takeRetainedValue() as? Int
        }
        return nil
    }
    
    private func getDoubleValue(_ identifier: CFString) -> Double? {
        if let value = IORegistryEntryCreateCFProperty(self.service, identifier, kCFAllocatorDefault, 0) {
            return value.takeRetainedValue() as? Double
        }
        return nil
    }
    
    private func getDictValue(_ identifier: CFString) -> [String: Any]? {
        if let value = IORegistryEntryCreateCFProperty(self.service, identifier, kCFAllocatorDefault, 0) {
            return value.takeRetainedValue() as? [String: Any]
        }
        return nil
    }
    
    private func getVoltage() -> Double? {
        if let value = self.getDoubleValue("Voltage" as CFString) {
            return value / 1000.0
        }
        return nil
    }
    
    private func getTemperature() -> Double? {
        if let value = IORegistryEntryCreateCFProperty(self.service, "Temperature" as CFString, kCFAllocatorDefault, 0),
           let temperature = value.takeRetainedValue() as? Double, temperature.isFinite && temperature > 0 {
            return temperature / 100.0
        }
        
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("AppleSmartBatteryPack"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            
            if let value = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0),
               let batteryData = value.takeRetainedValue() as? [String: Any],
               let temperature = batteryData["Temperature"] as? Double, temperature.isFinite && temperature > 0 {
                return temperature / 100.0
            }
        }
        
        let sensors = ["TB1T", "TB2T"].compactMap { SMC.shared.getValue($0) }.filter { $0.isFinite && $0 > 0 }
        if !sensors.isEmpty {
            return sensors.reduce(0, +) / Double(sensors.count)
        }
        
        return nil
    }
    
    private func getChargerData() -> [String: Any]? {
        if let chargerData = IORegistryEntryCreateCFProperty(self.service, "ChargerData" as CFString, kCFAllocatorDefault, 0) {
            return chargerData.takeRetainedValue() as? [String: Any]
        }
        return nil
    }
    
    private func getAdapterDetails() -> [String: Any]? {
        if let adapterDetails = IORegistryEntryCreateCFProperty(self.service, "AdapterDetails" as CFString, kCFAllocatorDefault, 0) {
            return adapterDetails.takeRetainedValue() as? [String: Any]
        }
        return nil
    }
}

// Top processes by power (watts), from the energy the kernel attributes to each process, read via
// the privileged helper.
nonisolated public final class ProcessReader: Reader<[TopProcess]>, @unchecked Sendable {
    private let sampler = ProcessStatsSampler(source: .helper) // task energy needs root
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(ModuleType.battery.stringValue)_processes", defaultValue: 8)
    }
    
    public override func setup() {
        self.popup = true
        self.preview = true
        self.setInterval(Store.shared.int(key: "\(ModuleType.battery.stringValue)_updateTopInterval", defaultValue: 2))
    }
    
    public override func pause() {
        super.pause()
        self.sampler.reset()
    }
    
    public override func stop() {
        super.stop()
        self.sampler.reset()
    }
    
    public override func read() {
        let limit = self.numberOfProcesses
        guard limit > 0 else { return }
        switch self.sampler.sample() {
        case .unavailable:
            self.callback([])
        case .baseline:
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.read() }
        case .changes(let elapsed, let changes):
            let processes = changes.compactMap { change -> TopProcess? in
                guard change.current.energy >= change.previous.energy else { return nil }
                let watts = Double(change.current.energy - change.previous.energy) / 1e9 / elapsed
                return watts > 0 ? TopProcess(pid: Int(change.current.pid), name: change.current.name, usage: watts) : nil
            }
            self.callback(Array(processes.sorted { $0.usage > $1.usage }.prefix(limit)))
        }
    }
}
