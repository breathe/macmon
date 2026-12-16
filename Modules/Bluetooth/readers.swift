import Foundation
import AppKit
import Kit
@preconcurrency import CoreBluetooth
import IOBluetooth
import IOKit.ps

// A device as one source reports it, before the sources are merged.
nonisolated internal struct bleDevice: Sendable {
    var name: String?
    var address: String
    var uuid: UUID?
    var batteryLevel: [BLEBattery]
    var vendorId: Int? = nil
    var productId: Int? = nil
}

nonisolated private struct ioDevice: Sendable {
    var name: String
    var address: String
    var rssi: Int8
    var isConnected: Bool
    var isPaired: Bool
}

// Paired and connected Bluetooth devices with their battery levels, merged from:
// - IOBluetooth: which devices are paired and connected, and their signal strength;
// - the HID event services in the IORegistry: batteries of keyboards, mice and trackpads;
// - the accessory power sources (what `pmset -g accps` prints): AirPods and similar, per part;
// - the Bluetooth preferences cache: last known levels and CoreBluetooth identifiers;
// - CoreBluetooth's standard battery service, for other BLE devices, scanned in short bursts.
nonisolated internal final class DevicesReader: Reader<[BLEDevice]>, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    // @unchecked Sendable: all mutable state is confined to `queue`, where CoreBluetooth also calls
    // back (the manager is created with it).
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.Bluetooth.DevicesReader")

    private var devices: [BLEDevice] = []
    private var devicesToRemove: [UUID] = []
    private var manager: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var initializedPeripherals: Set<UUID> = []
    private var bleLevels: [UUID: BLEBattery] = [:]
    private var accessoryCache: (ts: Date, value: [bleDevice])?

    // BLE scans run in bursts rather than continuously, to keep the radio idle most of the time.
    private static let scanDuration: TimeInterval = 15
    private static let scanInterval: TimeInterval = 120
    private var scanStartedAt: Date?
    private var lastScanAt: Date = .distantPast

    private static let accessoryTTL: TimeInterval = 10
    private static var batteryServiceUUID: CBUUID { CBUUID(string: "0x180F") }
    private static var batteryCharacteristicsUUID: CBUUID { CBUUID(string: "0x2A19") }

    init(callback: @escaping @MainActor @Sendable ([BLEDevice]?) -> Void = { _ in }) {
        super.init(.bluetooth, callback: callback)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    public override func start() {
        super.start()
        self.queue.async {
            // Creating the manager asks for the Bluetooth permission if it hasn't been decided yet.
            if self.manager == nil, CBManager.authorization != .denied, CBManager.authorization != .restricted {
                self.manager = CBCentralManager(delegate: self, queue: self.queue)
            }
        }
    }

    public override func stop() {
        super.stop()
        self.releaseManager()
    }

    public override func terminate() {
        self.releaseManager()
    }

    private func releaseManager() {
        self.queue.async {
            guard let manager = self.manager else { return }
            if manager.isScanning {
                manager.stopScan()
            }
            manager.delegate = nil
            self.manager = nil
            self.peripherals = [:]
            self.initializedPeripherals = []
        }
    }

    @objc private func willSleep() {
        self.queue.async {
            guard let manager = self.manager, manager.isScanning else { return }
            manager.stopScan()
            self.scanStartedAt = nil
        }
    }

    @objc private func didWake() {
        self.queue.async {
            guard let manager = self.manager else { return }
            self.startScan(manager)
        }
    }

    public override func read() {
        let hid = self.HIDDevices()
        var list = self.cacheDevices()
        let accessories = self.accessoryLevels()

        hid.forEach { v in
            if let idx = list.firstIndex(where: { $0.address == v.address }) {
                list[idx].batteryLevel = v.batteryLevel
                list[idx].vendorId = v.vendorId ?? list[idx].vendorId
                list[idx].productId = v.productId ?? list[idx].productId
            } else {
                list.append(v)
            }
        }

        let pairedDevices = DevicesReader.pairedDevices()

        let snapshot: [BLEDevice] = self.queue.sync {
            self.updateScanning()
            self.merge(paired: pairedDevices, known: list, hid: hid)
            self.updatePeripherals()
            self.applyAccessories(accessories, hid: hid)
            return self.devices.filter({ $0.RSSI != nil })
        }
        self.callback(snapshot)
    }

    // IOBluetooth and CoreBluetooth wait on the Bluetooth privacy permission: without it,
    // IOBluetoothDevice.pairedDevices() blocks indefinitely. Both are used only once access is
    // granted, and only on the reader's queue, never the main thread. HID and accessory batteries
    // need no permission.
    private static var bluetoothAllowed: Bool {
        CBManager.authorization == .allowedAlways
    }
    
    private static func pairedDevices() -> [ioDevice] {
        guard DevicesReader.bluetoothAllowed else { return [] }
        return IOBluetoothDevice.pairedDevices()?.compactMap({ item -> ioDevice? in
            guard let device = item as? IOBluetoothDevice, device.isPaired() || device.isConnected() else { return nil }
            return ioDevice(
                name: device.nameOrAddress,
                address: device.addressString,
                rssi: device.rssi(),
                isConnected: device.isConnected(),
                isPaired: device.isPaired()
            )
        }) ?? []
    }
    
    // MARK: - Merging (on `queue`)

    private func merge(paired: [ioDevice], known list: [bleDevice], hid: [bleDevice]) {
        self.devices = self.devices.filter { d in paired.contains(where: { $0.address == d.address }) }

        for device in paired {
            guard let data = list.first(where: { $0.address == device.address }) else { continue }

            let hasHID = hid.contains(where: { $0.address == device.address })
            let rssi = device.rssi == 127 ? (hasHID ? 100 : nil) : Int(device.rssi)
            if let idx = self.devices.firstIndex(where: { $0.address == data.address }) {
                self.devices[idx].RSSI = rssi
                self.devices[idx].batteryLevel = data.batteryLevel
                self.devices[idx].isPaired = device.isPaired
                self.devices[idx].isConnected = device.isConnected || hasHID
                if self.devices[idx].vendorId == nil { self.devices[idx].vendorId = data.vendorId }
                if self.devices[idx].productId == nil { self.devices[idx].productId = data.productId }
                continue
            }

            self.devices.append(BLEDevice(
                address: data.address,
                name: data.name ?? device.name,
                uuid: data.uuid,
                RSSI: rssi,
                batteryLevel: data.batteryLevel,
                isConnected: device.isConnected || hasHID,
                isPaired: device.isPaired,
                vendorId: data.vendorId,
                productId: data.productId
            ))
        }
    }

    // Connects to known BLE devices and reads their battery service; applies levels already read.
    private func updatePeripherals() {
        let found = self.manager?.retrievePeripherals(withIdentifiers: self.devices.compactMap({ $0.uuid })) ?? []
        for peripheral in found {
            let id = peripheral.identifier
            self.peripherals[id] = self.peripherals[id] ?? peripheral

            switch peripheral.state {
            case .disconnected:
                if let manager = self.manager, manager.state == .poweredOn {
                    manager.connect(peripheral, options: nil)
                }
            case .disconnecting:
                self.devicesToRemove.append(id)
            case .connected where !self.initializedPeripherals.contains(id):
                peripheral.delegate = self
                peripheral.discoverServices([DevicesReader.batteryServiceUUID])
                self.initializedPeripherals.insert(id)
            default:
                break
            }
        }

        for (i, d) in self.devices.enumerated() {
            if let uuid = d.uuid, let level = self.bleLevels[uuid] {
                self.devices[i].batteryLevel = [level]
            }
        }

        if !self.devicesToRemove.isEmpty {
            self.devices = self.devices.filter { d in
                guard let uuid = d.uuid else { return true }
                return !self.devicesToRemove.contains(uuid)
            }
            self.devicesToRemove = []
        }
    }

    private func applyAccessories(_ accessories: [bleDevice], hid: [bleDevice]) {
        var matched: Set<String> = []
        for accessory in accessories {
            if let idx = DevicesReader.accessoryDeviceIndex(accessory, devices: self.devices, hidDevices: hid, excluding: matched) {
                if !accessory.batteryLevel.isEmpty {
                    self.devices[idx].batteryLevel = accessory.batteryLevel
                }
                self.devices[idx].isConnected = true
                if self.devices[idx].RSSI == nil { self.devices[idx].RSSI = 100 }
                matched.insert(self.devices[idx].address)
                continue
            }

            self.devices.append(BLEDevice(
                address: accessory.address,
                name: accessory.name ?? "",
                uuid: accessory.uuid,
                RSSI: 100,
                batteryLevel: accessory.batteryLevel,
                isConnected: true,
                isPaired: false,
                vendorId: accessory.vendorId,
                productId: accessory.productId
            ))
            matched.insert(accessory.address)
        }
    }

    internal static func accessoryDeviceIndex(_ accessory: bleDevice, devices: [BLEDevice], hidDevices: [bleDevice], excluding: Set<String> = []) -> Int? {
        func normalized(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ":", with: "-").lowercased()
        }

        let candidates = devices.indices.filter({ !excluding.contains(devices[$0].address) })
        let address = normalized(accessory.address)
        if !address.isEmpty, let idx = candidates.first(where: { normalized(devices[$0].address) == address }) {
            return idx
        }

        let name = normalized(accessory.name ?? "")
        if !name.isEmpty {
            let hidAddresses = Set(hidDevices.filter({ normalized($0.name ?? "") == name }).map({ normalized($0.address) }))
            if hidAddresses.count > 1 { return nil }
            let hidMatches = candidates.filter({ hidAddresses.contains(normalized(devices[$0].address)) })
            if hidMatches.count == 1 { return hidMatches[0] }

            let nameMatches = candidates.filter({ normalized(devices[$0].name) == name })
            if nameMatches.count == 1 { return nameMatches[0] }
        }

        if let vendorId = accessory.vendorId, let productId = accessory.productId {
            let matches = candidates.filter({ devices[$0].vendorId == vendorId && devices[$0].productId == productId })
            if matches.count == 1 { return matches[0] }
        }

        return nil
    }

    // MARK: - Scanning (on `queue`)

    private func startScan(_ central: CBCentralManager) {
        guard self.active, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: [DevicesReader.batteryServiceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        self.scanStartedAt = Date()
        self.lastScanAt = Date()
    }

    private func updateScanning() {
        guard let manager = self.manager, manager.state == .poweredOn else { return }
        if manager.isScanning, let started = self.scanStartedAt, Date().timeIntervalSince(started) > DevicesReader.scanDuration {
            manager.stopScan()
            self.scanStartedAt = nil
        } else if !manager.isScanning, Date().timeIntervalSince(self.lastScanAt) > DevicesReader.scanInterval {
            self.startScan(manager)
        }
    }

    // MARK: - HID devices (keyboards, mice, trackpads)

    private func HIDDevices() -> [bleDevice] {
        guard let ioDevices = fetchIOService("AppleDeviceManagementHIDEventService") else {
            return []
        }

        var list: [bleDevice] = []
        ioDevices.filter{ $0.object(forKey: "BluetoothDevice") as? Bool == true }.forEach { (d: NSDictionary) in
            guard let name = d.object(forKey: "Product") as? String, let batteryPercent = d.object(forKey: "BatteryPercent") as? Int else {
                return
            }

            var address: String = ""
            if let addr = d.object(forKey: "DeviceAddress") as? String, !addr.isEmpty {
                address = addr
            } else if let addr = d.object(forKey: "SerialNumber") as? String, !addr.isEmpty {
                address = addr
            } else if let bleAddr = d.object(forKey: "BD_ADDR") as? Data, let addr = String(data: bleAddr, encoding: .utf8), !addr.isEmpty {
                address = addr
            }

            let vendorId = d.object(forKey: "VendorID") as? Int
            let productId = d.object(forKey: "ProductID") as? Int
            address = address.replacingOccurrences(of: ":", with: "-").lowercased()
            list.append(bleDevice(name: name, address: address, uuid: nil, batteryLevel: [BLEBattery(key: "battery", value: "\(batteryPercent)")], vendorId: vendorId, productId: productId))
        }

        return list
    }

    // MARK: - Bluetooth preferences cache

    private func cacheDevices() -> [bleDevice] {
        guard let cache = UserDefaults(suiteName: "/Library/Preferences/com.apple.Bluetooth"),
              let deviceCache = cache.object(forKey: "DeviceCache") as? [String: [String: Any]],
              let pairedDevices = cache.object(forKey: "PairedDevices") as? [String],
              let coreCache = cache.object(forKey: "CoreBluetoothCache") as? [String: [String: Any]] else {
            return []
        }

        var list: [bleDevice] = []
        deviceCache.filter({ pairedDevices.contains($0.key) }).forEach { (address: String, dict: [String: Any]) in
            let name = dict.first{ $0.key == "Name" }?.value as? String
            var uuid: UUID? = nil
            var batteryLevel: [BLEBattery] = []

            for key in ["BatteryPercent", "BatteryPercentCase", "BatteryPercentLeft", "BatteryPercentRight"] {
                if let pair = dict.first(where: { $0.key == key }) {
                    var percentage: Int = 0
                    switch pair.value {
                    case let value as Int:
                        percentage = value
                        if percentage == 1 {
                            percentage *= 100
                        }
                    case let value as Double:
                        percentage = Int(value*100)
                    default: continue
                    }

                    batteryLevel.append(BLEBattery(key: key, value: "\(percentage)"))
                }
            }

            coreCache.forEach { (key: String, dict: [String: Any]) in
                guard let field = dict.first(where: { $0.key == "DeviceAddress" }),
                      let value = field.value as? String,
                      value == address else {
                    return
                }
                uuid = UUID(uuidString: key)
            }

            list.append(bleDevice(name: name, address: address, uuid: uuid, batteryLevel: batteryLevel))
        }

        return list
    }

    // MARK: - CBCentralManager (on `queue`)

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn && self.active {
            self.startScan(central)
        } else if central.isScanning {
            central.stopScan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        self.devicesToRemove.append(peripheral.identifier)
        self.initializedPeripherals.remove(peripheral.identifier)
    }

    // MARK: - CBPeripheral (on `queue`)

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            error_msg("didDiscoverServices: \(error)")
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == DevicesReader.batteryServiceUUID }) else {
            error_msg("battery service not found, skipping")
            return
        }
        peripheral.discoverCharacteristics([DevicesReader.batteryCharacteristicsUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {}

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            error_msg("didDiscoverCharacteristicsFor: \(error)")
            return
        }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == DevicesReader.batteryCharacteristicsUUID }) else {
            error_msg("characteristics not found")
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            error_msg("didUpdateValueFor: \(error)")
            return
        }
        if let batteryLevel = characteristic.value?.first {
            self.bleLevels[peripheral.identifier] = BLEBattery(key: "battery", value: "\(batteryLevel)")
        }
    }

    // MARK: - Accessory power sources

    private func accessoryLevels() -> [bleDevice] {
        if let cache = self.queue.sync(execute: { self.accessoryCache }), Date().timeIntervalSince(cache.ts) < DevicesReader.accessoryTTL {
            return cache.value
        }
        let value = DevicesReader.fetchAccessoryLevels()
        self.queue.sync { self.accessoryCache = (Date(), value) }
        return value
    }

    // IOPSCopyPowerSourcesByType(kIOPSSourceForAccessories = 4) is exported by IOKit but not in the
    // public headers; looked up at runtime.
    private static func accessoryPowerSources() -> [[String: Any]] {
        typealias ByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType"),
              let blob = unsafeBitCast(symbol, to: ByType.self)(4)?.takeRetainedValue() else { return [] }
        let sources = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
        return sources.compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    // One device per accessory; multi-part accessories (AirPods: left, right, case) are grouped.
    static func fetchAccessoryLevels() -> [bleDevice] {
        struct Entry {
            let name: String
            let capacity: Int
            let accessoryIdentifier: String
            let partIdentifier: String?
            let groupIdentifier: String?
            let category: String?
            let isCharging: Bool
            let vendorId: Int?
            let productId: Int?
            let combinedParts: [[String: Any]]?
        }

        var entries: [Entry] = []
        for dict in DevicesReader.accessoryPowerSources() {
            guard let name = dict["Name"] as? String,
                  let capacity = dict["Current Capacity"] as? Int,
                  let accessoryId = dict["Accessory Identifier"] as? String else { continue }

            let isCharging: Bool
            if let charging = dict["Is Charging"] as? Bool {
                isCharging = charging
            } else if let state = dict["Power Source State"] as? String {
                isCharging = state == "AC Power"
            } else {
                isCharging = false
            }

            entries.append(Entry(
                name: name,
                capacity: capacity,
                accessoryIdentifier: accessoryId,
                partIdentifier: dict["Part Identifier"] as? String,
                groupIdentifier: dict["Group Identifier"] as? String,
                category: dict["Accessory Category"] as? String,
                isCharging: isCharging,
                vendorId: dict["Vendor ID"] as? Int,
                productId: dict["Product ID"] as? Int,
                combinedParts: dict["Combined Parts"] as? [[String: Any]]
            ))
        }

        var grouped: [String: [Entry]] = [:]
        var standalone: [Entry] = []
        for entry in entries {
            if let groupId = entry.groupIdentifier {
                grouped[groupId, default: []].append(entry)
            } else {
                standalone.append(entry)
            }
        }

        var out: [bleDevice] = []
        for entry in standalone {
            out.append(bleDevice(
                name: entry.name,
                address: entry.accessoryIdentifier,
                uuid: nil,
                batteryLevel: [BLEBattery(key: "battery", value: "\(entry.capacity)", charging: entry.isCharging)],
                vendorId: entry.vendorId,
                productId: entry.productId
            ))
        }

        for (_, group) in grouped {
            let combined = group.first(where: { $0.partIdentifier == "Combined" })
            let caseEntry = group.first(where: { $0.partIdentifier == "Case" || $0.category == "Audio Battery Case" })
            let displayName = combined?.name ?? group.first(where: { !($0.category ?? "").contains("Case") })?.name ?? group.first?.name ?? ""
            let accessoryId = combined?.accessoryIdentifier ?? group.first?.accessoryIdentifier ?? ""

            var levels: [BLEBattery] = []
            if let c = caseEntry {
                levels.append(BLEBattery(key: "case", value: "\(c.capacity)", charging: c.isCharging))
            }
            if let parts = combined?.combinedParts {
                for part in parts {
                    guard let partId = part["Part Identifier"] as? String,
                          let capacity = part["Current Capacity"] as? Int else { continue }
                    levels.append(BLEBattery(key: partId.lowercased(), value: "\(capacity)", charging: (part["Is Charging"] as? Bool) ?? false))
                }
            }
            if levels.isEmpty, let e = combined ?? group.first {
                levels.append(BLEBattery(key: "battery", value: "\(e.capacity)", charging: e.isCharging))
            }

            out.append(bleDevice(
                name: displayName,
                address: accessoryId,
                uuid: nil,
                batteryLevel: levels,
                vendorId: combined?.vendorId ?? group.first?.vendorId,
                productId: combined?.productId ?? group.first?.productId
            ))
        }

        return out
    }
}
