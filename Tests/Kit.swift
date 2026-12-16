import XCTest
import Synchronization
@testable import Kit

class KitTests: XCTestCase {
    func testUnitsGetReadableSpeed_byte() throws {
        XCTAssertEqual(Units(bytes: 0).getReadableSpeed(base: .byte), "0 KB/s")
        XCTAssertEqual(Units(bytes: 999).getReadableSpeed(base: .byte), "0 KB/s")
        XCTAssertEqual(Units(bytes: 1_000).getReadableSpeed(base: .byte), "1 KB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte), "500 KB/s")
        XCTAssertEqual(Units(bytes: 2_500_000).getReadableSpeed(base: .byte), "2.5 MB/s")
        XCTAssertEqual(Units(bytes: 150_000_000).getReadableSpeed(base: .byte), "150 MB/s")
        XCTAssertEqual(Units(bytes: 2_000_000_000).getReadableSpeed(base: .byte), "2.0 GB/s")
        XCTAssertEqual(Units(bytes: 2_000_000_000_000).getReadableSpeed(base: .byte), "2.0 TB/s")
        XCTAssertEqual(Units(bytes: -5).getReadableSpeed(base: .byte), "0 KB/s")
    }
    
    func testUnitsGetReadableSpeed_bit() throws {
        XCTAssertEqual(Units(bytes: 100).getReadableSpeed(base: .bit), "0 Kb/s")
        XCTAssertEqual(Units(bytes: 50_000).getReadableSpeed(base: .bit), "400 Kb/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .bit), "4.0 Mb/s")
        XCTAssertEqual(Units(bytes: 200_000_000).getReadableSpeed(base: .bit), "1.6 Gb/s")
        XCTAssertEqual(Units(bytes: 200_000_000_000).getReadableSpeed(base: .bit), "1.6 Tb/s")
    }
    
    func testUnitsGetReadableSpeed_fixedUnit() throws {
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte, unit: "KB"), "500.00 KB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .byte, unit: "MB"), "0.50 MB/s")
        XCTAssertEqual(Units(bytes: 500_000).getReadableSpeed(base: .bit, unit: "MB"), "4.00 Mb/s")
        XCTAssertEqual(Units(bytes: 1_250_000_000).getReadableSpeed(base: .byte, unit: "GB"), "1.25 GB/s")
        XCTAssertEqual(Units(bytes: 1_250_000_000_000).getReadableSpeed(base: .byte, unit: "TB"), "1.25 TB/s")
    }
    
    func testUnitsGetReadableSpeed_fixedUnitZero() throws {
        for unit in ["KB", "MB", "GB", "TB"] {
            for base in [DataSizeBase.byte, .bit] {
                XCTAssertEqual(Units(bytes: 0).getReadableSpeed(base: base, unit: unit, omitUnits: true), "0.00")
                XCTAssertEqual(Units(bytes: 1).getReadableSpeed(base: base, unit: unit, omitUnits: true), base == .bit && unit == "KB" ? "0.01" : "0.00")
            }
        }
    }
    
    func testUnitsGetReadableSpeed_fixedUnitPrecision() throws {
        XCTAssertEqual(Units(bytes: 4_900).getReadableSpeed(unit: "MB"), "0.00 MB/s")
        XCTAssertEqual(Units(bytes: 5_100).getReadableSpeed(unit: "MB"), "0.01 MB/s")
        XCTAssertEqual(Units(bytes: 10_000).getReadableSpeed(unit: "MB"), "0.01 MB/s")
        XCTAssertEqual(Units(bytes: 350_000).getReadableSpeed(unit: "MB"), "0.35 MB/s")
        XCTAssertEqual(Units(bytes: 1_260_000).getReadableSpeed(unit: "MB"), "1.26 MB/s")
        XCTAssertEqual(Units(bytes: 9_999_000).getReadableSpeed(unit: "MB"), "10.00 MB/s")
        XCTAssertEqual(Units(bytes: 12_340_000).getReadableSpeed(unit: "MB"), "12.34 MB/s")
        XCTAssertEqual(Units(bytes: 99_999_000).getReadableSpeed(unit: "MB"), "100.00 MB/s")
        XCTAssertEqual(Units(bytes: 123_450_000).getReadableSpeed(unit: "MB"), "123.45 MB/s")
        XCTAssertEqual(Units(bytes: 1_000_000_000).getReadableSpeed(unit: "KB"), "1000000.00 KB/s")
    }
    
    // Hardware details come from sysctl and the IORegistry, not system_profiler/diskutil.
    func testSystemKitHardwareInfo() {
        let device = SystemKit.shared.device
        print("SystemKit: model \(device.model.id) \(device.model.name); gpu \(device.info.gpu?.map { "\($0.name ?? "-") \($0.cores ?? 0) cores" } ?? []); ram \(device.info.ram?.dimms.map { "\($0.size ?? "-") \($0.type ?? "-")" } ?? []); disk \(device.info.disk?.map { "\($0.name ?? "-") \($0.size ?? 0) \($0.fileSystem ?? "-")" } ?? [])")
        XCTAssertFalse(device.model.id.isEmpty)
        XCTAssertNotNil(device.info.gpu?.first?.name)
        XCTAssertGreaterThan(device.info.gpu?.first?.cores ?? 0, 0)
        XCTAssertNotNil(device.info.ram?.dimms.first?.size)
        XCTAssertGreaterThan(device.info.disk?.first?.size ?? 0, 0)
    }
    
    func testRepeaterSlowsDownForPowerAndHeat() {
        XCTAssertEqual(RepeaterHub.slowdown(lowPower: false, thermal: .nominal), 1)
        XCTAssertEqual(RepeaterHub.slowdown(lowPower: false, thermal: .fair), 1)
        XCTAssertEqual(RepeaterHub.slowdown(lowPower: true, thermal: .nominal), 2)
        XCTAssertEqual(RepeaterHub.slowdown(lowPower: false, thermal: .serious), 2)
        XCTAssertEqual(RepeaterHub.slowdown(lowPower: true, thermal: .critical), 4)
    }
}

// Counts its reads. Reads come from the shared Repeater's queues; the count is atomic.
nonisolated private final class CountingReader: Reader<Int>, @unchecked Sendable {
    // @unchecked Sendable: its only state, `reads`, is atomic.
    let reads = Atomic<Int>(0)
    override func setup() {
        self.defaultInterval = 2
        self.fastWhileViewed = true
    }
    override func read() {
        self.reads.add(1, ordering: .relaxed)
    }
}

final class ReaderIntervalTests: XCTestCase {
    private func reads(_ reader: CountingReader, over seconds: TimeInterval) -> Int {
        let start = reader.reads.load(ordering: .relaxed)
        let waited = expectation(description: "waited")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { waited.fulfill() }
        wait(for: [waited], timeout: seconds + 5)
        return reader.reads.load(ordering: .relaxed) - start
    }

    // At rest it reads at its interval (2 s); while a view showing it is open (unlocked) every
    // second; and it goes back to 2 s when the view closes.
    @MainActor
    func testFastWhileViewed() {
        let reader = CountingReader(.CPU)
        reader.initStoreValues(title: "ReaderIntervalTests")
        reader.lock()
        reader.start()
        defer { reader.stop() }
        _ = self.reads(reader, over: 1.5) // past the first read at start
        let atRest = self.reads(reader, over: 6)
        reader.unlock()
        let viewed = self.reads(reader, over: 6)
        reader.lock()
        _ = self.reads(reader, over: 2.5)
        let closed = self.reads(reader, over: 6)
        XCTAssertTrue((2...4).contains(atRest), "at rest: \(atRest) reads in 6 s, expected about 3")
        XCTAssertTrue((5...8).contains(viewed), "viewed: \(viewed) reads in 6 s, expected about 6")
        XCTAssertTrue((2...4).contains(closed), "closed again: \(closed) reads in 6 s, expected about 3")
    }
}
