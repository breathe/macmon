import XCTest
import SwiftUI
import Kit
@testable import CPU

final class CPUTests: XCTestCase {
    // Renders the popup with representative data and saves a PNG for visual review.
    @MainActor
    func testPopupRenders() throws {
        let model = CPUPopupModel(processSlots: 4)
        let cores = SystemKit.shared.device.info.cpu?.cores?.count ?? 12
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            let t = Double(i)
            var load = CPU_Load()
            load.userLoad = 0.25 + 0.15 * sin(t / 7)
            load.systemLoad = 0.08 + 0.04 * sin(t / 5)
            load.totalUsage = load.userLoad + load.systemLoad
            load.idleLoad = 1 - load.totalUsage
            load.usagePerCore = (0..<cores).map { min(1, max(0, load.totalUsage + 0.35 * sin(Double($0) + t / 4))) }
            load.usageSCores = 0.42
            load.usagePCores = 0.18
            model.update(load, at: start.addingTimeInterval(t))
        }
        model.temperature = 47.5
        var frequency = CPU_Frequency()
        frequency.value = 2_840
        frequency.sCore = 3_910
        frequency.pCore = 2_160
        model.frequency = frequency
        var average = CPU_AverageLoad()
        average.load1 = 3.21; average.load5 = 2.87; average.load15 = 2.64
        model.average = average
        model.processes = [
            TopProcess(pid: Int(ProcessInfo.processInfo.processIdentifier), name: "Tests", usage: 98.9),
            TopProcess(pid: 626, name: "WindowServer", usage: 41.8),
            TopProcess(pid: 0, name: "kernel_task", usage: 19.2)
        ]
        
        let renderer = ImageRenderer(content: CPUPopupView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, Constants.Popup.width, accuracy: 1)
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cpu-popup.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        print("CPU popup snapshot: \(url.path) (\(Int(image.size.width))x\(Int(image.size.height)))")
    }
}
