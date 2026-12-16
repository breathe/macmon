import XCTest
import Kit
@testable import Disk

final class DiskReaderTests: XCTestCase {
    @MainActor
    func testProcessReaderAgainstHelper() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let got = expectation(description: "process list")
        var rows: [Disk_process] = []
        let reader = ProcessReader(.disk) { value in
            if let value, !value.isEmpty, rows.isEmpty { rows = value; got.fulfill() }
        }
        reader.initStoreValues(title: "Disk")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 15)
        reader.stop()
        for p in rows { print("Disk process \(p.name): read \(p.read) B/s, write \(p.write) B/s") }
        XCTAssertTrue(rows.allSatisfy { $0.read >= 0 && $0.write >= 0 && ($0.read > 0 || $0.write > 0) })
    }

    @MainActor
    func testPopupRenders() throws {
        let model = DiskPopupModel(processSlots: 3)
        var d = drive()
        d.mediaName = "Macintosh HD"; d.BSDName = "disk3s1"; d.model = "APPLE SSD AP8192Z"; d.fileSystem = "apfs"; d.connectionType = "PCI"
        d.root = true; d.size = 8_000_000_000_000; d.free = 2_900_000_000_000
        var smart = smart_t(); smart.temperature = 38; smart.life = 99; smart.powerOnHours = 812; smart.powerCycles = 140; smart.totalWritten = 41_000_000_000_000
        d.smart = smart
        var disks = Disks(); disks.append(d)
        model.capacity(disks)
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            var tick = Disks(); var t = d
            t.activity = stats(read: Int64(40_000_000 * max(0, sin(Double(i) / 6))), write: Int64(12_000_000 * max(0, cos(Double(i) / 9))))
            tick.append(t)
            model.activity(tick, at: start.addingTimeInterval(Double(i)))
        }
        model.smart(disks)
        model.processes = [Disk_process(pid: 1, name: "mds_stores", read: 9_400_000, write: 120_000), Disk_process(pid: 2, name: "Xcode", read: 0, write: 3_200_000)]
        try renderSnapshot(DiskPopupView(model: model), name: "disk-popup")
    }
}
