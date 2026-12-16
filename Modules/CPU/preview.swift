import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the settings preview shows. Fed by the module even while the preview is closed, so the
// history is ready when it opens.
@Observable
final class CPUPreviewModel {
    var load: CPU_Load?
    var average: CPU_AverageLoad?
    var frequency: CPU_Frequency?
    var processes: [TopProcess] = []
    var processSlots: Int
    var history = HistoryBuffer(capacity: 600)

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ load: CPU_Load, at date: Date = Date()) {
        self.load = load
        self.history.append([load.totalUsage, load.systemLoad], at: date)
    }
}

// MARK: - Host

internal class Preview: SwiftUIPreview {
    private let model: CPUPreviewModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }

    public init(_ module: ModuleType) {
        self.model = CPUPreviewModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(type: module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(CPUPreviewView(model: self.model, module: self.module.stringValue))
    }

    public func numberOfProcessesUpdated() {
        self.model.processSlots = self.numberOfProcesses
    }

    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        self.model.processes = list
    }

    internal func loadCallback(_ value: CPU_Load) {
        self.model.update(value)
    }

    public func averageCallback(_ value: CPU_AverageLoad?) {
        guard let value else { return }
        self.model.average = value
    }

    public func frequencyCallback(_ value: CPU_Frequency?) {
        guard let value else { return }
        self.model.frequency = value
    }
}

// MARK: - View

private enum CPUPreviewColors {
    static let system = Color.red
    static let user = Color.blue
    static let idle = Color.secondary.opacity(0.3)

    static func core(_ type: coreType, module: String) -> Color {
        let (key, fallback): (String, SColor) = switch type {
        case .efficiency: ("eCoresColor", .teal)
        case .super: ("sCoresColor", .orange)
        default: ("pCoresColor", .indigo)
        }
        let color = SColor.fromString(Store.shared.string(key: "\(module)_\(key)", defaultValue: fallback.key)).additional as? NSColor
        return Color(nsColor: color ?? fallback.additional as? NSColor ?? .systemBlue)
    }
}

struct CPUPreviewView: View {
    let model: CPUPreviewModel
    let module: String

    private var cpu: cpu_s? { SystemKit.shared.device.info.cpu }

    // "6 efficiency · 12 performance"
    private var clusters: String {
        guard let cpu = self.cpu else { return "" }
        return [cpu.eCores.map { "\($0) efficiency" }, cpu.pCores.map { "\($0) performance" }, cpu.sCores.map { "\($0) super" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    // Each core with its number within its type ("Performance core 3").
    private var cores: [(core: core_s, title: String)] {
        var counts: [coreType: Int] = [:]
        return (self.cpu?.cores ?? []).map { core in
            counts[core.type, default: 0] += 1
            let kind = switch core.type {
            case .efficiency: "Efficiency core"
            case .performance: "Performance core"
            case .super: "Super core"
            default: "Core"
            }
            return (core, "\(localizedString(kind)) \(counts[core.type] ?? 0)")
        }
    }

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            PreviewSection {
                HStack(spacing: 16) {
                    let load = self.model.load
                    PreviewRing(value: load?.totalUsage ?? 0, segments: [
                        (load?.systemLoad ?? 0, CPUPreviewColors.system),
                        (load?.userLoad ?? 0, CPUPreviewColors.user)
                    ], label: "CPU usage")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(self.cpu?.name ?? localizedString("Unknown")).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(self.clusters).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        PreviewCapsule(parts: [
                            (load?.systemLoad ?? 0, CPUPreviewColors.system),
                            (load?.userLoad ?? 0, CPUPreviewColors.user)
                        ], height: 9)
                        HStack {
                            PreviewLegendValue(color: CPUPreviewColors.system, title: "System", value: PopupFormat.percent(load?.systemLoad ?? 0))
                            Spacer()
                            PreviewLegendValue(color: CPUPreviewColors.user, title: "User", value: PopupFormat.percent(load?.userLoad ?? 0))
                            Spacer()
                            PreviewLegendValue(color: CPUPreviewColors.idle, title: "Idle", value: PopupFormat.percent(load?.idleLoad ?? 0))
                        }
                    }
                }
            }

            PreviewSection("Usage history") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("total", color: .accentColor, filled: true),
                    HistorySeries("system", color: CPUPreviewColors.system, dashed: true)
                ], height: 120)
            }

            if !self.cores.isEmpty {
                PreviewSection("Load per core") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 8) {
                        ForEach(self.cores, id: \.core.id) { item in
                            let usage = self.model.load?.usagePerCore
                            let index = Int(item.core.id)
                            PreviewBar(item.title, value: usage.flatMap { $0.indices.contains(index) ? $0[index] : nil },
                                       color: CPUPreviewColors.core(item.core.type, module: self.module))
                        }
                    }
                }
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Average load") {
                    PopupDetailRow(localizedString("1 minute"), self.model.average.map { String(format: "%.2f", $0.load1) } ?? "–")
                    PopupDetailRow(localizedString("5 minutes"), self.model.average.map { String(format: "%.2f", $0.load5) } ?? "–")
                    PopupDetailRow(localizedString("15 minutes"), self.model.average.map { String(format: "%.2f", $0.load15) } ?? "–")
                }
                PreviewSection("Frequency") {
                    PopupDetailRow(localizedString("All cores"), CPUPreviewView.mhz(self.model.frequency?.value))
                    if self.cpu?.eCores != nil {
                        PopupDetailRow(localizedString("Efficiency cores"), CPUPreviewView.mhz(self.model.frequency?.eCore))
                    }
                    if self.cpu?.pCores != nil {
                        PopupDetailRow(localizedString("Performance cores"), CPUPreviewView.mhz(self.model.frequency?.pCore))
                    }
                    if self.cpu?.sCores != nil {
                        PopupDetailRow(localizedString("Super cores"), CPUPreviewView.mhz(self.model.frequency?.sCore))
                    }
                }
            }

            if self.model.processSlots > 0 {
                PreviewSection("Top processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots, value: { String(format: "%.1f%%", $0.usage) })
                }
            }
        }
    }

    private static func mhz(_ value: Double?) -> String {
        value.map { "\(Int($0)) MHz" } ?? "–"
    }
}
