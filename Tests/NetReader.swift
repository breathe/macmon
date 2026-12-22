import XCTest
import Kit
@testable import Net

final class NetReaderTests: XCTestCase {
    @MainActor
    func testProcessReaderAgainstHelper() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let got = expectation(description: "process list")
        var rows: [Network_Process] = []
        let reader = ProcessReader(.network) { value in
            if let value, !value.isEmpty, rows.isEmpty { rows = value; got.fulfill() }
        }
        reader.initStoreValues(title: "Network")
        reader.unlock()
        reader.start()
        // Waits for two samples, plus whatever it takes for some process to move data.
        wait(for: [got], timeout: 30)
        reader.stop()
        for p in rows { print("Network process \(p.name): down \(p.download) B/s, up \(p.upload) B/s") }
        XCTAssertTrue(rows.allSatisfy { $0.download >= 0 && $0.upload >= 0 })
        XCTAssertLessThan(rows.map { $0.download + $0.upload }.max() ?? 0, 10_000_000_000, "implausible rate")
    }

    func testICMPChecksum() {
        // RFC 1071's example: the one's-complement sum of these words is 0xddf2.
        XCTAssertEqual(ConnectivityReader.checksum([0x00, 0x01, 0xf2, 0x03, 0xf4, 0xf5, 0xf6, 0xf7]), ~UInt16(0xddf2))
        // A packet carrying its own checksum sums to zero.
        var packet: [UInt8] = [8, 0, 0, 0, 0x12, 0x34, 0x00, 0x07, 1, 2, 3]
        let sum = ConnectivityReader.checksum(packet)
        packet[2] = UInt8(sum >> 8); packet[3] = UInt8(sum & 0xff)
        XCTAssertEqual(ConnectivityReader.checksum(packet), 0)
    }

    // Pings localhost, so no traffic leaves the machine. The user's host setting is put back.
    @MainActor
    func testConnectivityReaderPingsLocalhost() {
        let key = "Network_ICMPHost", modeKey = "Network_connectivityMode"
        let savedHost = Store.shared.exist(key: key) ? Store.shared.string(key: key, defaultValue: "") : nil
        let savedMode = Store.shared.exist(key: modeKey) ? Store.shared.string(key: modeKey, defaultValue: "") : nil
        defer {
            if let savedHost { Store.shared.set(key: key, value: savedHost) } else { Store.shared.remove(key) }
            if let savedMode { Store.shared.set(key: modeKey, value: savedMode) } else { Store.shared.remove(modeKey) }
        }
        Store.shared.set(key: key, value: "127.0.0.1")
        Store.shared.set(key: modeKey, value: "icmp")

        let got = expectation(description: "replies")
        var values: [Network_Connectivity] = []
        // A reader first hands over the value it saved last (this host shares the installed app's
        // database), before it has pinged anything: that one isn't a reply, so it is skipped.
        var restored = 0
        let reader = ConnectivityReader(.network) { value in
            guard let value else { return }
            if restored > 0 { restored -= 1; return }
            values.append(value)
            if values.count == 3 { got.fulfill() }
        }
        if reader.value != nil { restored = 1 }
        reader.initStoreValues(title: "Network")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 20)
        reader.stop()
        print("ICMP localhost:", values.map { "\($0.status) \(String(format: "%.2f", $0.latency)) ms" })
        XCTAssertTrue(values.prefix(3).allSatisfy { $0.status && $0.latency > 0 && $0.latency < 1000 })
    }

    @MainActor
    func testUsageReaderReadsPrimaryInterface() {
        let got = expectation(description: "usage")
        var values: [Network_Usage] = []
        let reader = UsageReader(.network) { value in
            guard let value else { return }
            values.append(value)
            if values.count == 5 { got.fulfill() }
        }
        reader.initStoreValues(title: "Network")
        reader.unlock()
        reader.start()
        // A few seconds of one-per-second reads, so some carry a real rate.
        wait(for: [got], timeout: 20)
        reader.stop()
        let last = values[4]
        print("Network usage: \(last.interface?.displayName ?? "-") (\(last.interface?.BSDName ?? "-")) \(last.connectionType?.rawValue ?? "-") down \(last.bandwidth.download) B/s up \(last.bandwidth.upload) B/s ip \(last.laddr.v4 ?? "-")")
        XCTAssertNotNil(last.interface, "no interface details")
        // Every published rate must be a plausible per-second change, never raw byte counters.
        XCTAssertTrue(values.allSatisfy { $0.bandwidth.download >= 0 && $0.bandwidth.upload >= 0 })
        XCTAssertLessThan(values.map { max($0.bandwidth.download, $0.bandwidth.upload) }.max() ?? 0, 1_250_000_000, "rate above 10 Gbit/s")
    }

    @MainActor
    func testPopupRenders() throws {
        let model = NetworkPopupModel(processSlots: 3, downloadColor: .blue, uploadColor: .red, base: .byte, speedUnit: NetworkSpeedUnitAuto, totalsSince: Date().addingTimeInterval(-86_400 * 3))
        let start = Date().addingTimeInterval(-180)
        var usage = Network_Usage()
        usage.interface = Network_interface(status: true, displayName: "Wi-Fi", BSDName: "en0", address: "a4:cf:99:12:34:56", transmitRate: 1_200)
        usage.connectionType = .wifi
        usage.status = true
        usage.laddr = Network_addr(v4: "192.168.1.23")
        usage.dns = ["192.168.1.1", "1.1.1.1"]
        usage.wifiLocationAuthorization = .authorized
        usage.wifiDetails.ssid = "Home"; usage.wifiDetails.RSSI = -52; usage.wifiDetails.noise = -94
        usage.wifiDetails.standard = "802.11ax"; usage.wifiDetails.security = "WPA3 Personal"; usage.wifiDetails.channel = "149 (5 GHz, 80 MHz)"
        usage.wifiDetails.countryCode = "US"
        usage.total = Bandwidth(upload: 3_400_000_000, download: 41_000_000_000)
        for i in 0..<180 {
            usage.bandwidth = Bandwidth(upload: Int64(400_000 * max(0, cos(Double(i) / 11))), download: Int64(6_000_000 * max(0, sin(Double(i) / 7))))
            model.update(usage, at: start.addingTimeInterval(Double(i)))
        }
        for i in 0..<20 { model.update(Network_Connectivity(status: true, latency: 12 + Double(i % 5), jitter: 1.4)) }
        model.processes = [Network_Process(pid: 1, name: "Safari", download: 5_100_000, upload: 80_000), Network_Process(pid: 2, name: "nsurlsessiond", download: 900_000, upload: 12_000)]
        try renderSnapshot(NetworkPopupView(model: model), name: "network-popup")
    }
    
    @MainActor
    func testSettingsRender() throws {
        let settings = Settings(.network)
        settings.load(widgets: [.speed, .text])
        try renderViewSnapshot(settings, width: 620, name: "network-settings")
    }
    
    @MainActor
    func testPopupSettingsRender() throws {
        let view = try XCTUnwrap(Popup(.network).settings())
        try renderViewSnapshot(view, width: 620, name: "network-popup-settings")
    }
}
