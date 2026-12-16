import XCTest
import Kit
@testable import Battery

final class BatteryReaderTests: XCTestCase {
    @MainActor
    func testProcessReaderAgainstHelper() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let got = expectation(description: "process list")
        var rows: [TopProcess] = []
        let reader = ProcessReader(.battery) { value in
            if let value, !value.isEmpty, rows.isEmpty { rows = value; got.fulfill() }
        }
        reader.initStoreValues(title: "Battery")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 15)
        reader.stop()
        for p in rows { print("Battery process \(p.name): \(String(format: "%.3f", p.usage)) W") }
        XCTAssertTrue(rows.allSatisfy { $0.usage > 0 && $0.usage < 200 }, "per-process watts out of range")
        XCTAssertLessThan(rows.reduce(0) { $0 + $1.usage }, 200, "total watts implausible")
    }

    @MainActor
    func testUsageReaderReadsBattery() {
        let got = expectation(description: "usage")
        var value: Battery_Usage?
        let reader = UsageReader(.battery) { usage in
            if let usage, value == nil { value = usage; got.fulfill() }
        }
        reader.initStoreValues(title: "Battery")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 10)
        reader.stop()
        guard let usage = value else { return }
        print("Battery: \(Int(usage.level * 100))% \(usage.powerSource) charging=\(usage.isCharging) health=\(usage.health)% cycles=\(usage.cycles) power=\(usage.batteryPower) W adapter=\(usage.ACwatts) W temp=\(usage.temperature ?? -1)")
        XCTAssertTrue((0...1).contains(usage.level))
        XCTAssertTrue((1...100).contains(usage.health))
    }

    @MainActor
    func testPopupRenders() throws {
        let model = BatteryPopupModel(processSlots: 3, shortTime: true)
        var usage = Battery_Usage()
        usage.powerSource = "AC Power"; usage.isCharging = true; usage.level = 0.72; usage.cycles = 143; usage.health = 96
        usage.designedCapacity = 8_579; usage.maxCapacity = 8_236; usage.currentCapacity = 5_930
        usage.current = 3_120; usage.voltage = 12.71; usage.temperature = 31.4; usage.batteryPower = 39.6
        usage.ACwatts = 140; usage.adapterPower = 58.2; usage.adapterVoltage = 28.0; usage.chargingCurrent = 3_200; usage.chargingVoltage = 13_020
        usage.timeToCharge = 47; usage.available = true
        let start = Date().addingTimeInterval(-600)
        for i in 0..<120 {
            usage.level = 0.5 + Double(i) * 0.0018
            usage.batteryPower = 30 + 12 * sin(Double(i) / 9)
            model.update(usage, at: start.addingTimeInterval(Double(i) * 5))
        }
        model.processes = [TopProcess(pid: 1, name: "WindowServer", usage: 3.42), TopProcess(pid: 2, name: "Xcode", usage: 1.07)]
        try renderSnapshot(BatteryPopupView(model: model), name: "battery-popup")
    }
    
    @MainActor
    func testSettingsRender() throws {
        let settings = Settings(.battery)
        settings.load(widgets: [.battery, .text])
        try renderViewSnapshot(settings, width: 560, name: "battery-settings")
    }
}
