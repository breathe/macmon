import XCTest
import SwiftUI
import Kit
@testable import GPU

final class GPUTests: XCTestCase {
    // Renders the popup with representative data and saves a PNG for visual review; the path is
    // printed in the test log.
    @MainActor
    func testPopupRenders() throws {
        let model = GPUPopupModel(processSlots: 4)
        var info = GPU_Info(id: "gpu0", type: GPU_types.integrated.rawValue, IOClass: "AGXAcceleratorG17X", model: "M5 Max")
        info.cores = 40
        info.renderUtilization = 0.37
        info.tilerUtilization = 0.18
        info.memory = 3_543_662_592
        info.memoryAllocated = 14_285_619_200
        info.frequencyMax = 1620
        info.activeResidency = 0.41
        info.throttled = 0
        info.powerTarget = "80-89%"
        info.fps = 61.9
        info.thermalState = 0
        
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            let t = Double(i)
            info.utilization = min(max(0.35 + 0.25 * sin(t / 9) + (i > 90 ? 0.3 : 0), 0), 1)
            info.power = 1.2 + 2.4 * (info.utilization ?? 0)
            info.frequency = 338 + 900 * (info.utilization ?? 0)
            model.update(info, at: start.addingTimeInterval(t))
        }
        model.processes = [
            TopProcess(pid: Int(ProcessInfo.processInfo.processIdentifier), name: "Tests", usage: 12.3),
            TopProcess(pid: 1, name: "WindowServer", usage: 4.1),
            TopProcess(pid: 2, name: "Safari Graphics", usage: 0.8)
        ]
        model.neural = [TopProcess(pid: 1, name: "Photos", usage: 412_000_000), TopProcess(pid: 2, name: "Safari", usage: 131_072)]
        
        let content = GPUPopupView(model: model).background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.width, Constants.Popup.width, accuracy: 1)
        XCTAssertGreaterThan(image.size.height, 250)
        
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gpu-popup.png")
        try png.write(to: url)
        print("GPU popup snapshot: \(url.path) (\(Int(image.size.width))x\(Int(image.size.height)))")
    }
}
