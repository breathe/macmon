import XCTest
import SwiftUI
import Kit
@testable import CPU
@testable import Disk
@testable import Net

// Renders the settings-window previews with representative data, for visual review.
final class PreviewRenderTests: XCTestCase {
    @MainActor
    private func render<V: View>(_ view: V, name: String) throws {
        let host = NSHostingView(rootView: view.frame(width: 668))
        host.sizingOptions = [.intrinsicContentSize]
        try renderViewSnapshot(host, width: 700, name: name)
    }

    @MainActor
    func testCPUPreviewRenders() throws {
        let model = CPUPreviewModel(processSlots: 4)
        let start = Date().addingTimeInterval(-300)
        let cores = SystemKit.shared.device.info.cpu?.cores?.count ?? 8
        for i in 0..<300 {
            var load = CPU_Load()
            load.systemLoad = 0.08 + 0.05 * sin(Double(i) / 13)
            load.userLoad = 0.25 + 0.2 * sin(Double(i) / 7)
            load.totalUsage = load.systemLoad + load.userLoad
            load.idleLoad = 1 - load.totalUsage
            load.usagePerCore = (0..<cores).map { 0.1 + 0.8 * abs(sin(Double($0 + i) / 5)) }
            model.update(load, at: start.addingTimeInterval(Double(i)))
        }
        model.average = CPU_AverageLoad(load1: 3.42, load5: 2.91, load15: 2.33)
        model.frequency = CPU_Frequency(value: 2840, eCore: 1980, pCore: 3720, sCore: nil)
        model.processes = [TopProcess(pid: 1, name: "WindowServer", usage: 12.4), TopProcess(pid: 2, name: "Xcode", usage: 8.1)]
        try self.render(CPUPreviewView(model: model, module: "CPU"), name: "cpu-preview")
    }

    @MainActor
    func testDiskPreviewRenders() throws {
        let model = DiskPreviewModel(processSlots: 3, mainID: "main")
        var main = drive()
        main.uuid = "main"; main.mediaName = "Macintosh HD"; main.BSDName = "disk3s1"; main.model = "APPLE SSD AP8192Z"
        main.fileSystem = "apfs"; main.connectionType = "PCI"; main.root = true; main.size = 8_000_000_000_000; main.free = 2_900_000_000_000
        main.encrypted = true
        var external = drive()
        external.uuid = "ext"; external.mediaName = "Backup"; external.fileSystem = "apfs"; external.removable = true
        external.size = 2_000_000_000_000; external.free = 600_000_000_000
        var disks = Disks(); disks.append(main); disks.append(external)
        model.drives = disks.array
        let start = Date().addingTimeInterval(-200)
        for i in 0..<200 {
            var tick = Disks(); var t = main
            t.activity = stats(read: Int64(40_000_000 * max(0, sin(Double(i) / 6))), write: Int64(12_000_000 * max(0, cos(Double(i) / 9))))
            t.activity.readBytes = 912_000_000_000; t.activity.writeBytes = 344_000_000_000
            tick.append(t)
            model.activity(tick, at: start.addingTimeInterval(Double(i)))
        }
        var smart = smart_t()
        smart.temperature = 38; smart.life = 99; smart.powerOnHours = 812; smart.powerCycles = 140
        smart.totalRead = 61_000_000_000_000; smart.totalWritten = 41_000_000_000_000
        smart.criticalWarning = 0; smart.availableSpare = 100; smart.spareThreshold = 10; smart.unsafeShutdowns = 3; smart.mediaErrors = 0
        model.smart = smart
        model.processes = [Disk_process(pid: 1, name: "mds_stores", read: 9_400_000, write: 120_000)]
        try self.render(DiskPreviewView(model: model, module: "Disk"), name: "disk-preview")
    }

    @MainActor
    func testNetworkPreviewRenders() throws {
        let model = NetworkPreviewModel(processSlots: 2)
        var usage = Network_Usage()
        usage.interface = Network_interface(status: true, displayName: "Wi-Fi", BSDName: "en0", address: "a4:cf:99:12:34:56", transmitRate: 1_200)
        usage.connectionType = .wifi
        usage.status = true
        usage.laddr = Network_addr(v4: "192.168.1.23")
        usage.dns = ["192.168.1.1", "1.1.1.1"]
        usage.wifiDetails.ssid = "Home"; usage.wifiDetails.RSSI = -52; usage.wifiDetails.noise = -94
        usage.wifiDetails.standard = "802.11ax"; usage.wifiDetails.security = "WPA3 Personal"; usage.wifiDetails.channel = "149"
        usage.total = Bandwidth(upload: 3_400_000_000, download: 41_000_000_000)
        let start = Date().addingTimeInterval(-200)
        for i in 0..<200 {
            usage.bandwidth = Bandwidth(upload: Int64(400_000 * max(0, cos(Double(i) / 11))), download: Int64(6_000_000 * max(0, sin(Double(i) / 7))))
            model.update(usage, at: start.addingTimeInterval(Double(i)))
        }
        for i in 0..<240 { model.update(Network_Connectivity(status: i % 37 != 0, latency: 14, jitter: 2)) }
        model.processes = [Network_Process(pid: 1, name: "Safari", download: 5_100_000, upload: 80_000)]
        try self.render(NetworkPreviewView(model: model, module: "Network"), name: "network-preview")
    }
}
