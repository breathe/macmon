import XCTest
import Kit
@testable import RAM

final class RAMReaderTests: XCTestCase {
    @MainActor
    func testProcessReaderAgainstHelper() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let got = expectation(description: "process list")
        var rows: [TopProcess] = []
        let reader = ProcessReader(.RAM) { value in
            if let value, !value.isEmpty, rows.isEmpty { rows = value; got.fulfill() }
        }
        reader.initStoreValues(title: "RAM")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 15)
        reader.stop()
        for p in rows { print("RAM process \(p.name): \(Int(p.usage / 1_048_576)) MiB") }
        XCTAssertGreaterThan(rows.first?.usage ?? 0, 50_000_000, "largest process should use real memory")
        XCTAssertEqual(rows.map(\.usage), rows.map(\.usage).sorted(by: >), "sorted by memory")
    }

    @MainActor
    func testPopupRenders() throws {
        let model = RAMPopupModel(processSlots: 3)
        let gb = 1_073_741_824.0
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            let used = 70 + 8 * sin(Double(i) / 10)
            model.update(RAM_Usage(total: 128 * gb, used: used * gb, free: (128 - used) * gb, active: 40 * gb, inactive: 20 * gb,
                                   wired: 12 * gb, compressed: 6 * gb, app: (used - 18) * gb, cache: 22 * gb,
                                   swap: Swap(total: 2 * gb, used: 0.4 * gb, free: 1.6 * gb),
                                   pressure: Pressure(level: 1, value: .normal, percentage: 31 + i / 10),
                                   swapins: 0, swapouts: 0), at: start.addingTimeInterval(Double(i)))
        }
        model.processes = [TopProcess(pid: 626, name: "WindowServer", usage: 2.6 * gb), TopProcess(pid: 1, name: "Xcode", usage: 1.1 * gb)]
        try renderSnapshot(RAMPopupView(model: model), name: "ram-popup")
    }
    
    @MainActor
    func testNotificationsRender() throws {
        try renderViewSnapshot(Notifications(.RAM), width: 620, name: "ram-notifications")
    }
}
