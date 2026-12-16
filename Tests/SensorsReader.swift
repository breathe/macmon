import XCTest
import Kit
@testable import Sensors

final class SensorsReaderTests: XCTestCase {
    // Reads the real SMC: fans and temperatures should be there on any Apple Silicon Mac.
    @MainActor
    func testReaderFindsSensors() {
        let got = expectation(description: "sensors")
        var value: Sensors_List?
        let reader = SensorsReader { list in
            if let list, value == nil { value = list; got.fulfill() }
        }
        reader.initStoreValues(title: "Sensors")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 10)
        reader.stop()
        let sensors = value?.sensors ?? []
        let temperatures = sensors.filter { $0.type == .temperature && $0.group != .unknown }
        let fans = sensors.compactMap { $0 as? Fan }.filter { !$0.isComputed }
        print("Sensors: \(sensors.count) total, \(temperatures.count) temperatures, fans: \(fans.map { "\($0.name) \(Int($0.value)) RPM (\(Int($0.minSpeed))–\(Int($0.maxSpeed)))" })")
        XCTAssertFalse(temperatures.isEmpty, "no temperature sensors")
        XCTAssertTrue(temperatures.allSatisfy { $0.value > 0 && $0.value < 110 })
        XCTAssertTrue(fans.allSatisfy { $0.value >= 0 && $0.maxSpeed >= $0.minSpeed })
    }

    func testSensorsListRoundTripsThroughJSON() throws {
        let list = Sensors_List([
            Sensor(key: "TC0P", name: "CPU proximity", value: 48.5, group: .CPU, type: .temperature, platforms: Platform.all),
            Fan(id: 0, key: "F0Ac", name: "Left fan", minSpeed: 1200, maxSpeed: 6000, value: 2400)
        ])
        let decoded = try JSONDecoder().decode(Sensors_List.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(decoded.sensors.map(\.key), ["TC0P", "F0Ac"])
        XCTAssertEqual(decoded.sensors.first?.value, 48.5)
        XCTAssertEqual((decoded.sensors.last as? Fan)?.maxSpeed, 6000)
    }

    @MainActor
    func testPopupRenders() throws {
        let model = SensorsPopupModel(fanValue: .rpm, showUnknown: false)
        var sensors: [Sensor_p] = [
            Fan(id: 0, key: "F0Ac", name: "Left fan", minSpeed: 1200, maxSpeed: 6000, value: 2400),
            Fan(id: 1, key: "F1Ac", name: "Right fan", minSpeed: 1200, maxSpeed: 6000, value: 2350),
            Sensor(key: "Average CPU", name: "Average CPU", value: 52, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true),
            Sensor(key: "Hottest CPU", name: "Hottest CPU", value: 67, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true),
            Sensor(key: "TB0T", name: "Battery", value: 31, group: .sensor, type: .temperature, platforms: Platform.all),
            Sensor(key: "PSTR", name: "System total", value: 23.4, group: .sensor, type: .power, platforms: Platform.all),
            Sensor(key: "VD0R", name: "DC In", value: 20.1, group: .sensor, type: .voltage, platforms: Platform.all)
        ]
        model.setSensors(sensors)
        for i in 0..<120 {
            sensors[2].value = 50 + 8 * sin(Double(i) / 10)
            model.update(sensors)
        }
        model.expanded = ["Average CPU"]
        try renderSnapshot(SensorsPopupView(model: model), name: "sensors-popup")
    }
    
    @MainActor
    func testSettingsRender() throws {
        let settings = Settings(.sensors)
        settings.setList([
            Sensor(key: "TC0P", name: "CPU proximity", value: 48, group: .CPU, type: .temperature, platforms: Platform.all),
            Sensor(key: "PSTR", name: "System total", value: 23, group: .sensor, type: .power, platforms: Platform.all),
            Fan(id: 0, key: "F0Ac", name: "Left fan", minSpeed: 1200, maxSpeed: 6000, value: 2400)
        ])
        settings.load(widgets: [.mini])
        try renderViewSnapshot(settings, width: 620, name: "sensors-settings")
    }
}
