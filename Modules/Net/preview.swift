import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the settings preview shows. Fed by the module even while the preview is closed.
@Observable
final class NetworkPreviewModel {
    static let connectivityLength = 300

    var usage: Network_Usage?
    var connectivity: Network_Connectivity?
    var connectivityHistory: [Bool] = []
    var processes: [Network_Process] = []
    var processSlots: Int
    var history = RawHistory(capacity: 600)
    var base: DataSizeBase = .byte
    var speedUnit: String = NetworkSpeedUnitAuto

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ usage: Network_Usage, at date: Date = Date()) {
        self.usage = usage
        self.history.append([Double(usage.bandwidth.download), Double(usage.bandwidth.upload)], at: date)
    }

    func update(_ connectivity: Network_Connectivity?) {
        self.connectivity = connectivity
        guard let connectivity else { return }
        self.connectivityHistory.append(connectivity.status)
        if self.connectivityHistory.count > NetworkPreviewModel.connectivityLength {
            self.connectivityHistory.removeFirst(self.connectivityHistory.count - NetworkPreviewModel.connectivityLength)
        }
    }

    func speed(_ bytes: Double) -> String {
        Units(bytes: Int64(bytes)).getReadableSpeed(base: self.base, unit: self.speedUnit)
    }
}

// MARK: - Host

internal class Preview: SwiftUIPreview {
    private let model: NetworkPreviewModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }

    public init(_ module: ModuleType) {
        self.model = NetworkPreviewModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(type: module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(NetworkPreviewView(model: self.model, module: self.module.stringValue))
    }

    public func numberOfProcessesUpdated() {
        self.model.processSlots = self.numberOfProcesses
    }

    public func processCallback(_ list: [Network_Process]?) {
        guard let list else { return }
        self.model.processes = list
    }

    public func usageCallback(_ value: Network_Usage) {
        let title = self.module.stringValue
        self.model.base = DataSizeBase(rawValue: Store.shared.string(key: "\(title)_base", defaultValue: "byte")) ?? .byte
        self.model.speedUnit = networkSpeedUnit(from: Store.shared.string(key: "\(title)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
        self.model.update(value)
    }

    public func connectivityCallback(_ value: Network_Connectivity?) {
        self.model.update(value)
    }
}

// MARK: - View

struct NetworkPreviewView: View {
    let model: NetworkPreviewModel
    let module: String

    private func color(_ key: String, _ fallback: SColor) -> Color {
        let color = SColor.fromString(Store.shared.string(key: "\(self.module)_\(key)", defaultValue: fallback.key)).additional as? NSColor
        return Color(nsColor: color ?? fallback.additional as? NSColor ?? .systemBlue)
    }

    var body: some View {
        let download = self.color("downloadColor", .secondBlue)
        let upload = self.color("uploadColor", .secondRed)
        let usage = self.model.usage

        VStack(spacing: Constants.Settings.margin) {
            PreviewSection {
                HStack(spacing: 0) {
                    NetworkRate(title: "Downloading", value: self.model.speed(Double(usage?.bandwidth.download ?? 0)),
                                active: (usage?.bandwidth.download ?? 0) > 0, color: download)
                    NetworkRate(title: "Uploading", value: self.model.speed(Double(usage?.bandwidth.upload ?? 0)),
                                active: (usage?.bandwidth.upload ?? 0) > 0, color: upload)
                }
            }

            PreviewSection("Usage history") {
                PopupHistoryChart(self.model.history.scaled, series: [
                    HistorySeries("download", color: download, filled: true),
                    HistorySeries("upload", color: upload)
                ], note: self.model.history.peak > 0 ? "peak \(self.model.speed(self.model.history.peak))" : nil,
                   percentAxis: false, height: 120)
            }

            PreviewSection("Connectivity history") {
                ConnectivityGrid(history: self.model.connectivityHistory, length: NetworkPreviewModel.connectivityLength)
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Details") {
                    PopupDetailRow(localizedString("Total upload"), Units(bytes: usage?.total.upload ?? 0).getReadableMemory())
                    PopupDetailRow(localizedString("Total download"), Units(bytes: usage?.total.download ?? 0).getReadableMemory())
                    NetworkStatusRow(title: "Status", up: usage?.status)
                    NetworkStatusRow(title: "Internet connection", up: self.model.connectivity?.status)
                    PopupDetailRow(localizedString("Latency"), self.model.connectivity.map { "\(Int($0.latency)) ms" } ?? "–")
                    PopupDetailRow("Jitter", self.model.connectivity.map { "\(Int($0.jitter)) ms" } ?? "–")
                }
                PreviewSection("Interface") {
                    NetworkInterfaceRows(usage: usage)
                }
            }

            PreviewSection("Address") {
                PopupDetailRow(localizedString("Local IP"), NetworkPreviewView.localIP(usage))
                PopupDetailRow(localizedString("DNS Server"), usage.map { $0.dns.isEmpty ? localizedString("Unknown") : $0.dns.joined(separator: ", ") } ?? localizedString("Unknown"))
            }

            if self.model.processSlots > 0 {
                PreviewSection("Top processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { self.model.speed(Double($0.upload)) + " ↑" },
                                     secondary: { self.model.speed(Double($0.download)) + " ↓" })
                }
            }
        }
    }

    private static func localIP(_ usage: Network_Usage?) -> String {
        if let v4 = usage?.laddr.v4, !v4.isEmpty { return v4 }
        if let v6 = usage?.laddr.v6, !v6.isEmpty { return v6 }
        return localizedString("Unknown")
    }
}

private struct NetworkRate: View {
    let title: String
    let value: String
    let active: Bool
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text(self.value).font(.system(size: 24, weight: .light)).monospacedDigit()
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(self.active ? self.color : self.color.opacity(0.25)).frame(width: 11, height: 11)
                Text(localizedString(self.title)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct NetworkStatusRow: View {
    let title: String
    let up: Bool?

    var body: some View {
        HStack {
            Text(localizedString(self.title)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            PreviewStatus(self.up)
        }
        .font(.system(size: 11))
    }
}

private struct NetworkInterfaceRows: View {
    let usage: Network_Usage?

    var body: some View {
        let wifi = self.usage?.connectionType == .wifi ? self.usage?.wifiDetails : nil
        if let interface = self.usage?.interface {
            PopupDetailRow(localizedString("Interface"), "\(interface.displayName) (\(interface.BSDName))")
            HStack {
                Text(localizedString("Status")).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                PreviewStatus(interface.status)
            }
            .font(.system(size: 11))
            PopupDetailRow(localizedString("Physical address"), interface.address)
            PopupDetailRow(localizedString("Speed"), "\(Int(interface.transmitRate.rounded())) Mbps")
        } else {
            PopupDetailRow(localizedString("Interface"), localizedString("Unknown"))
        }
        PopupDetailRow(localizedString("Connection type"), self.usage?.connectionType?.rawValue.capitalized ?? localizedString("Unknown"))
        if let ssid = wifi?.ssid {
            PopupDetailRow(localizedString("Network"), ssid)
        }
        if let bssid = wifi?.bssid {
            PopupDetailRow("BSSID", bssid)
        }
        if let standard = wifi?.standard {
            PopupDetailRow(localizedString("Standard"), standard)
        }
        if let security = wifi?.security {
            PopupDetailRow(localizedString("Security"), security)
        }
        if let channel = wifi?.channel {
            let extras = [wifi?.channelBand, wifi?.channelWidth].compactMap { $0 }
            PopupDetailRow(localizedString("Channel"), extras.isEmpty ? channel : "\(channel) (\(extras.joined(separator: ", ")))")
        }
        if let rssi = wifi?.RSSI {
            PopupDetailRow(localizedString("Signal"), wifi?.noise.map { "\(rssi) dBm (\(localizedString("Noise")): \($0) dBm)" } ?? "\(rssi) dBm")
        }
    }
}

// The last checks as a grid of squares, oldest first: green up, red down, gray not yet checked.
private struct ConnectivityGrid: View {
    let history: [Bool]
    let length: Int
    private let rows = 6

    var body: some View {
        Canvas { context, size in
            let columns = max(1, self.length / self.rows)
            let gap: CGFloat = 2
            let cell = min((size.width - gap * CGFloat(columns - 1)) / CGFloat(columns), (size.height - gap * CGFloat(self.rows - 1)) / CGFloat(self.rows))
            let padding = self.length - self.history.count
            for index in 0..<(columns * self.rows) {
                let column = index / self.rows, row = index % self.rows
                let rect = CGRect(x: CGFloat(column) * (cell + gap), y: CGFloat(row) * (cell + gap), width: cell, height: cell)
                let value: Bool? = index >= padding ? self.history[index - padding] : nil
                let color: Color = value == true ? .green : value == false ? .red : .secondary.opacity(0.15)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
            }
        }
        .frame(height: 78)
    }
}
