import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so the history
// chart is already filled when it opens.
@Observable
final class NetworkPopupModel {
    struct Rate {
        let date: Date
        let download: Double
        let upload: Double
    }

    static let historyLength = 180
    static let connectivityLength = 90

    var usage: Network_Usage?
    var rates: [Rate] = []
    var connectivity: Network_Connectivity?
    var latencies: [Double] = []
    var jitters: [Double] = []
    var processes: [Network_Process] = []
    var processSlots: Int
    var totalsSince: Date?

    var downloadColor: Color
    var uploadColor: Color
    var base: DataSizeBase
    var speedUnit: String

    init(processSlots: Int, downloadColor: Color, uploadColor: Color, base: DataSizeBase, speedUnit: String, totalsSince: Date?) {
        self.processSlots = processSlots
        self.downloadColor = downloadColor
        self.uploadColor = uploadColor
        self.base = base
        self.speedUnit = speedUnit
        self.totalsSince = totalsSince
    }

    func update(_ usage: Network_Usage, at date: Date = Date()) {
        self.usage = usage
        self.rates.append(Rate(date: date, download: Double(usage.bandwidth.download), upload: Double(usage.bandwidth.upload)))
        if self.rates.count > NetworkPopupModel.historyLength {
            self.rates.removeFirst(self.rates.count - NetworkPopupModel.historyLength)
        }
    }

    func update(_ connectivity: Network_Connectivity?) {
        self.connectivity = connectivity
        guard let connectivity, connectivity.status else { return }
        self.latencies.append(connectivity.latency)
        self.jitters.append(connectivity.jitter)
        if self.latencies.count > NetworkPopupModel.connectivityLength { self.latencies.removeFirst() }
        if self.jitters.count > NetworkPopupModel.connectivityLength { self.jitters.removeFirst() }
    }

    func resetConnectivity() {
        self.connectivity = nil
        self.latencies = []
        self.jitters = []
    }

    // The busiest moment in the window; rates are drawn relative to it.
    var peak: Double {
        self.rates.reduce(0) { max($0, $1.download, $1.upload) }
    }

    var history: HistoryBuffer {
        let peak = self.peak
        var buffer = HistoryBuffer(capacity: NetworkPopupModel.historyLength)
        for rate in self.rates {
            buffer.append([peak > 0 ? rate.download / peak : 0, peak > 0 ? rate.upload / peak : 0], at: rate.date)
        }
        return buffer
    }

    func speed(_ bytesPerSecond: Double) -> String {
        Units(bytes: Int64(bytesPerSecond)).getReadableSpeed(base: self.base, unit: self.speedUnit)
    }

    // Changes in these change which rows are shown, so the popup window needs resizing.
    var layoutSignature: [AnyHashable] {
        [self.usage?.connectionType?.rawValue, self.usage?.interface == nil, self.usage?.dns.count,
         self.usage?.wifiLocationAuthorization?.rawValue, self.usage?.wifiDetails.standard == nil,
         self.usage?.wifiDetails.channel == nil, self.connectivity == nil, self.totalsSince == nil, self.processSlots]
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: NetworkPopupModel
    public var locationPermissionAction: (() -> Void)?
    private var resetObserver: NSObjectProtocol?

    private static let totalsSinceKey = "Network_totalsSince"

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }
    private static func base(_ title: String) -> DataSizeBase {
        DataSizeBase(rawValue: Store.shared.string(key: "\(title)_base", defaultValue: "byte")) ?? .byte
    }
    private static func speedUnit(_ title: String) -> String {
        networkSpeedUnit(from: Store.shared.string(key: "\(title)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
    }
    private static func color(_ title: String, _ key: String, _ fallback: SColor) -> Color {
        let color = SColor.fromString(Store.shared.string(key: "\(title)_\(key)", defaultValue: fallback.key))
        return Color(nsColor: color.additional as? NSColor ?? fallback.additional as? NSColor ?? .systemGray)
    }

    public override init(_ module: ModuleType) {
        let title = module.stringValue
        let since = Store.shared.int(key: Popup.totalsSinceKey, defaultValue: 0)
        self.model = NetworkPopupModel(
            processSlots: Store.shared.int(key: "\(title)_processes", defaultValue: 8),
            downloadColor: Popup.color(title, "downloadColor", .secondBlue),
            uploadColor: Popup.color(title, "uploadColor", .secondRed),
            base: Popup.base(title),
            speedUnit: Popup.speedUnit(title),
            totalsSince: since > 0 ? Date(timeIntervalSince1970: TimeInterval(since)) : nil
        )
        super.init(module)

        self.resetObserver = NotificationCenter.default.addObserver(forName: .resetTotalNetworkUsage, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.totalsReset() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        if let observer = self.resetObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func makeView() -> AnyView {
        AnyView(NetworkPopupView(model: self.model, actions: NetworkPopupActions(
            resetTotals: { NotificationCenter.default.post(name: .resetTotalNetworkUsage, object: nil) },
            locationPermission: { [weak self] in self?.locationPermissionAction?() }
        )))
    }

    public func usageCallback(_ value: Network_Usage) {
        // Units may have been changed in settings.
        self.model.base = Popup.base(self.title)
        self.model.speedUnit = Popup.speedUnit(self.title)
        self.changingLayout { self.model.update(value) }
    }

    public func connectivityCallback(_ value: Network_Connectivity?) {
        self.changingLayout { self.model.update(value) }
    }

    public func resetConnectivityView() {
        self.changingLayout { self.model.resetConnectivity() }
    }

    public func processCallback(_ list: [Network_Process]) {
        self.model.processes = list
    }

    public func numberOfProcessesUpdated() {
        self.changingLayout { self.model.processSlots = self.numberOfProcesses }
    }

    private func totalsReset() {
        let now = Date()
        Store.shared.set(key: Popup.totalsSinceKey, value: Int(now.timeIntervalSince1970))
        self.changingLayout { self.model.totalsSince = now }
    }

    private func changingLayout(_ update: () -> Void) {
        let before = self.model.layoutSignature
        update()
        if before != self.model.layoutSignature { self.contentSizeChanged() }
    }

    // MARK: Settings

    override func makeSettings() -> AnyView {
        AnyView(SettingsSection {
            SettingsColorPicker("Color of download", key: "\(self.title)_downloadColor", defaultValue: .secondBlue) { [weak self] in
                guard let self else { return }
                self.model.downloadColor = Popup.color(self.title, "downloadColor", .secondBlue)
            }
            SettingsColorPicker("Color of upload", key: "\(self.title)_uploadColor", defaultValue: .secondRed) { [weak self] in
                guard let self else { return }
                self.model.uploadColor = Popup.color(self.title, "uploadColor", .secondRed)
            }
        })
    }
}

// MARK: - View

struct NetworkPopupActions {
    var resetTotals: () -> Void = {}
    var locationPermission: () -> Void = {}
}

struct NetworkPopupView: View {
    let model: NetworkPopupModel
    var actions = NetworkPopupActions()

    var body: some View {
        PopupContainer {
            if let usage = self.model.usage {
                HStack(alignment: .top, spacing: 0) {
                    PopupStat(caption: "download") { self.rate(Double(usage.bandwidth.download), color: self.model.downloadColor) }
                    PopupStat(caption: "upload") { self.rate(Double(usage.bandwidth.upload), color: self.model.uploadColor) }
                }
            }

            PopupSection("History (3 min)") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("download", color: self.model.downloadColor, filled: true),
                    HistorySeries("upload", color: self.model.uploadColor)
                ], note: self.model.peak > 0 ? "peak \(self.model.speed(self.model.peak))" : nil, percentAxis: false)
            }

            if let usage = self.model.usage {
                PopupSection("Totals") {
                    VStack(spacing: 3) {
                        PopupDetailRow("Downloaded", Units(bytes: usage.total.download).getReadableMemory())
                        PopupDetailRow("Uploaded", Units(bytes: usage.total.upload).getReadableMemory())
                        HStack {
                            if let since = self.model.totalsSince {
                                Text("Since \(since.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            NetworkLinkButton(title: "Reset", action: self.actions.resetTotals)
                        }
                    }
                }

                PopupSection("Connection") {
                    VStack(spacing: 3) {
                        NetworkStatusRow(title: "Status", up: usage.status)
                        if let connectivity = self.model.connectivity {
                            NetworkStatusRow(title: "Internet", up: connectivity.status)
                            if connectivity.status {
                                PopupDetailRow("Latency", NetworkPopupView.average(self.model.latencies))
                                PopupDetailRow("Jitter", NetworkPopupView.average(self.model.jitters))
                            }
                        }
                    }
                }

                NetworkInterfaceSection(usage: usage, locationPermission: self.actions.locationPermission)
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { self.model.speed(Double($0.upload)) + " ↑" },
                                     secondary: { self.model.speed(Double($0.download)) + " ↓" })
                }
            }
        }
    }

    private func rate(_ value: Double, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(value > 0 ? color : color.opacity(0.25)).frame(width: 8, height: 8)
            Text(self.model.speed(value))
        }
    }

    static func average(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "Unknown" }
        return String(format: "%.1f ms", values.reduce(0, +) / Double(values.count))
    }
}

private struct NetworkLinkButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: self.action) {
            Text(self.title).foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .font(.system(size: 10))
    }
}

private struct NetworkStatusRow: View {
    let title: String
    let up: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(self.title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Circle().fill(self.up ? Color.green : Color.red).frame(width: 7, height: 7)
            Text(self.up ? "Connected" : "Disconnected")
        }
        .font(.system(size: 11))
    }
}

private struct NetworkInterfaceSection: View {
    let usage: Network_Usage
    let locationPermission: () -> Void

    var body: some View {
        PopupSection("Interface") {
            VStack(spacing: 3) {
                if let interface = self.usage.interface {
                    PopupDetailRow("Interface", self.interfaceName(interface))
                    PopupDetailRow("Physical address", interface.address)
                    if interface.transmitRate > 0 {
                        PopupDetailRow("Link speed", "\(Int(interface.transmitRate.rounded())) Mbps")
                    }
                } else {
                    PopupDetailRow("Interface", "Unknown")
                }

                if self.usage.connectionType == .wifi {
                    self.wifi
                }

                PopupDetailRow("Local IP", self.localIP)
                ForEach(Array(self.usage.dns.enumerated()), id: \.offset) { index, server in
                    PopupDetailRow(index == 0 ? "DNS" : "", server)
                }
            }
        }
    }

    @ViewBuilder private var wifi: some View {
        let wifi = self.usage.wifiDetails
        let authorization = self.usage.wifiLocationAuthorization
        if authorization == .notDetermined || authorization == .denied {
            HStack {
                Text("Network").foregroundStyle(.secondary)
                Spacer(minLength: 8)
                NetworkLinkButton(title: authorization == .notDetermined ? "Allow access to Wi-Fi details" : "Open Location Settings", action: self.locationPermission)
            }
            .font(.system(size: 11))
        } else {
            PopupDetailRow("Network", wifi.ssid ?? "Unknown")
        }
        if let rssi = wifi.RSSI {
            PopupDetailRow("Signal", wifi.noise.map { "\(rssi) dBm · noise \($0) dBm" } ?? "\(rssi) dBm")
        }
        if let standard = wifi.standard {
            PopupDetailRow("Standard", [standard, wifi.security].compactMap { $0 }.joined(separator: " · "))
        }
        if let channel = wifi.channel {
            PopupDetailRow("Channel", channel)
        }
    }

    private func interfaceName(_ interface: Network_interface) -> String {
        let detail = [interface.BSDName, self.usage.wifiDetails.countryCode].compactMap { $0 }.filter { !$0.isEmpty }
        return detail.isEmpty ? interface.displayName : "\(interface.displayName) (\(detail.joined(separator: ", ")))"
    }

    private var localIP: String {
        if let v4 = self.usage.laddr.v4, !v4.isEmpty { return v4 }
        if let v6 = self.usage.laddr.v6, !v6.isEmpty { return v6 }
        return "Unknown"
    }
}
