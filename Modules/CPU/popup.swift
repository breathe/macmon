import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so the history
// chart is already filled when it opens.
@Observable
final class CPUPopupModel {
    var load: CPU_Load?
    var temperature: Double?
    var frequency: CPU_Frequency?
    var average: CPU_AverageLoad?
    var history = HistoryBuffer()
    var processes: [TopProcess] = []
    var processSlots: Int

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ load: CPU_Load, at date: Date = Date()) {
        self.load = load
        self.history.append([load.totalUsage, load.systemLoad], at: date)
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: CPUPopupModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }

    public override init(_ module: ModuleType) {
        self.model = CPUPopupModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(CPUPopupView(model: self.model))
    }

    public func loadCallback(_ value: CPU_Load) {
        self.model.update(value)
    }

    public func temperatureCallback(_ value: Double?) {
        self.model.temperature = value
    }

    public func frequencyCallback(_ value: CPU_Frequency?) {
        self.model.frequency = value
    }

    public func averageCallback(_ value: CPU_AverageLoad?) {
        self.model.average = value
    }

    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        self.model.processes = list
    }

    public func numberOfProcessesUpdated() {
        guard self.model.processSlots != self.numberOfProcesses else { return }
        self.model.processSlots = self.numberOfProcesses
        self.contentSizeChanged()
    }
}

// MARK: - View

private enum CPUColors {
    static let system = Color.red
    static let user = Color.blue
    static let efficiency = Color.teal
    static let performance = Color.indigo
    static let superCore = Color.orange

    static func color(for type: coreType?) -> Color {
        switch type {
        case .efficiency: return CPUColors.efficiency
        case .super: return CPUColors.superCore
        default: return CPUColors.performance
        }
    }
}

struct CPUPopupView: View {
    let model: CPUPopupModel
    private let cpu = SystemKit.shared.device.info.cpu

    var body: some View {
        PopupContainer {
            PopupSubtitle(self.title)

            if let load = self.model.load {
                HStack(alignment: .top, spacing: 0) {
                    PopupStat(caption: "usage") {
                        UsageRing(value: load.totalUsage, segments: [
                            (load.systemLoad, CPUColors.system),
                            (load.userLoad, CPUColors.user)
                        ], label: "CPU usage")
                    }
                    PopupStat(self.model.temperature.map { temperature($0) } ?? "—", caption: "temperature")
                    PopupStat(self.model.frequency?.value.map { String(format: "%.2f", $0 / 1000) } ?? "—", caption: "GHz average")
                }
            }

            PopupSection("History (2 min)") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("usage", color: .accentColor, filled: true),
                    HistorySeries("system", color: CPUColors.system, dashed: true)
                ])
            }

            if let load = self.model.load, !load.usagePerCore.isEmpty {
                PopupSection("Cores") {
                    CPUCores(load: load, frequency: self.model.frequency, cores: self.cpu?.cores ?? [])
                }
            }

            PopupSection("Details") {
                VStack(spacing: 3) {
                    if let load = self.model.load {
                        PopupDetailRow("System · User · Idle", "\(PopupFormat.percent(load.systemLoad)) · \(PopupFormat.percent(load.userLoad)) · \(PopupFormat.percent(load.idleLoad))")
                    }
                    if let average = self.model.average {
                        PopupDetailRow("Load average", String(format: "%.2f · %.2f · %.2f", average.load1, average.load5, average.load15))
                    }
                    PopupDetailRow("Uptime", CPUPopupView.uptime)
                }
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots, value: { String(format: "%.1f%%", $0.usage) })
                }
            }
        }
    }

    private var title: String {
        let name = (self.cpu?.name ?? "CPU").replacingOccurrences(of: "Apple ", with: "")
        let parts: [(Int32?, String)] = [(self.cpu?.sCores, "super"), (self.cpu?.pCores, "performance"), (self.cpu?.eCores, "efficiency")]
        let counts = parts.compactMap { count, label in (count ?? 0) > 0 ? "\(count!) \(label)" : nil }
        let total = parts.reduce(0) { $0 + Int($1.0 ?? 0) }
        return total > 0 ? "\(name) · \(total) cores (\(counts.joined(separator: " + ")))" : name
    }

    private static var uptime: String {
        guard let boot = SystemKit.shared.device.bootDate else { return "Unknown" }
        let formatter = DateComponentsFormatter()
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter.string(from: boot, to: Date()) ?? "Unknown"
    }
}

private struct CPUCores: View {
    let load: CPU_Load
    let frequency: CPU_Frequency?
    let cores: [core_s]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // One bar per core, colored by core type.
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(self.load.usagePerCore.enumerated()), id: \.offset) { index, usage in
                    let type = self.cores.first { $0.id == Int32(index) }?.type
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1.5).fill(.quaternary)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(CPUColors.color(for: type))
                            .frame(height: max(1, 28 * min(max(usage, 0), 1)))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Usage per core")

            VStack(spacing: 3) {
                self.cluster("Super", CPUColors.superCore, self.load.usageSCores, self.frequency?.sCore)
                self.cluster("Performance", CPUColors.performance, self.load.usagePCores, self.frequency?.pCore)
                self.cluster("Efficiency", CPUColors.efficiency, self.load.usageECores, self.frequency?.eCore)
            }
        }
    }

    @ViewBuilder
    private func cluster(_ name: String, _ color: Color, _ usage: Double?, _ mhz: Double?) -> some View {
        if let usage {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let mhz {
                    Text(String(format: "%.2f GHz", mhz / 1000)).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(PopupFormat.percent(usage))
                    .monospacedDigit()
                    .frame(minWidth: 42, alignment: .trailing)
            }
            .font(.system(size: 11))
        }
    }
}
