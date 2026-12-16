import XCTest
import Kit
@testable import GPU

// Drives the GPU process reader against the live helper (skipped without it).
final class GPUProcessReaderTests: XCTestCase {
    @MainActor
    func testRowsCarryGPUMemory() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let got = expectation(description: "process list")
        var rows: [TopProcess] = []
        let reader = ProcessReader(.GPU) { value in
            if let value, !value.isEmpty, rows.isEmpty { rows = value; got.fulfill() }
        }
        reader.initStoreValues(title: "GPU")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 10)
        reader.stop()
        
        for p in rows { print("GPU process \(p.pid) \(p.name): \(p.usage)% \(Int((p.memory ?? 0) / 1_048_576)) MiB") }
        // Regression: memory once arrived as Double(bitPattern:) of the byte count (≈1e-315).
        XCTAssertTrue(rows.allSatisfy { ($0.memory ?? 0) == 0 || ($0.memory ?? 0) >= 1 }, "memory values look like reinterpreted bits")
        XCTAssertTrue(rows.contains { ($0.memory ?? 0) > 1_000_000 }, "expected at least one process with GPU memory")
    }
}
