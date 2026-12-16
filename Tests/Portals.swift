import XCTest
import SwiftUI
import Kit
@testable import CPU
@testable import RAM
@testable import Disk
@testable import Net
@testable import Battery
@testable import Clock

// Renders dashboard tiles with representative data, at a tile's size.
final class PortalTests: XCTestCase {
    @MainActor
    private func render<V: View>(_ view: V, height: CGFloat, name: String) throws {
        let host = NSHostingView(rootView: view.frame(width: 268, height: height))
        host.frame = NSRect(x: 0, y: 0, width: 268, height: height)
        try renderViewSnapshot(host, width: 300, name: name)
    }

    @MainActor
    func testCPUTile() throws {
        let model = CPUPortalModel()
        var load = CPU_Load()
        load.totalUsage = 0.42; load.systemLoad = 0.14; load.userLoad = 0.28; load.idleLoad = 0.58
        load.usageECores = 0.21; load.usagePCores = 0.55
        load.usagePerCore = (0..<18).map { 0.1 + 0.8 * abs(sin(Double($0))) }
        model.load = load
        try self.render(CPUPortalView(model: model, name: "CPU"), height: 120, name: "portal-cpu")
    }

    @MainActor
    func testRAMTile() throws {
        let model = RAMPortalModel()
        let gb = 1_073_741_824.0
        model.usage = RAM_Usage(total: 128 * gb, used: 78 * gb, free: 50 * gb, active: 40 * gb, inactive: 20 * gb,
                                wired: 12 * gb, compressed: 6 * gb, app: 60 * gb, cache: 22 * gb,
                                swap: Swap(total: 2 * gb, used: 0.4 * gb, free: 1.6 * gb),
                                pressure: Pressure(level: 1, value: .normal, percentage: 31), swapins: 0, swapouts: 0)
        try self.render(RAMPortalView(model: model, name: "RAM"), height: 80, name: "portal-ram")
    }

    @MainActor
    func testDiskTile() throws {
        let model = DiskPortalModel()
        var d = drive()
        d.mediaName = "Macintosh HD"; d.BSDName = "disk3s1"; d.size = 2_000_000_000_000; d.free = 700_000_000_000
        model.drive = d
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            var t = d
            t.activity = stats(read: Int64(40_000_000 * max(0, sin(Double(i) / 6))), write: Int64(12_000_000 * max(0, cos(Double(i) / 9))))
            model.activity(t, at: start.addingTimeInterval(Double(i)))
        }
        try self.render(DiskPortalView(model: model, name: "Disk"), height: 120, name: "portal-disk")
    }

    @MainActor
    func testNetworkTile() throws {
        let model = NetworkPortalModel()
        var usage = Network_Usage()
        usage.laddr = Network_addr(v4: "192.168.1.23")
        let start = Date().addingTimeInterval(-120)
        for i in 0..<120 {
            usage.bandwidth = Bandwidth(upload: Int64(400_000 * max(0, cos(Double(i) / 11))), download: Int64(6_000_000 * max(0, sin(Double(i) / 7))))
            model.update(usage, at: start.addingTimeInterval(Double(i)))
        }
        try self.render(NetworkPortalView(model: model, name: "Network"), height: 90, name: "portal-network")
    }

    @MainActor
    func testBatteryTile() throws {
        let model = BatteryPortalModel()
        var usage = Battery_Usage()
        usage.level = 0.72; usage.isCharging = true; usage.health = 96; usage.powerSource = "AC Power"
        model.usage = usage
        try self.render(BatteryPortalView(model: model), height: 70, name: "portal-battery")
    }

    @MainActor
    func testClockTile() throws {
        let model = ClockPortalModel()
        let now = Date()
        model.clocks = [
            Clock_t(id: "local", name: "Local time", format: "HH:mm:ss", tz: "local", value: now),
            Clock_t(id: "tokyo", name: "Tokyo", format: "HH:mm", tz: "Asia/Tokyo", value: now)
        ]
        try self.render(ClockPortalView(model: model), height: 110, name: "portal-clock")
    }
}
