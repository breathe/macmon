import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so the history
// chart is already filled when it opens.
@Observable
final class RAMPopupModel {
    var usage: RAM_Usage?
    var history = HistoryBuffer()
    var processes: [TopProcess] = []
    var processSlots: Int

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ usage: RAM_Usage, at date: Date = Date()) {
        self.usage = usage
        self.history.append([usage.usage, usage.pressure.percentage.map { Double($0) / 100 }], at: date)
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: RAMPopupModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }

    public override init(_ module: ModuleType) {
        self.model = RAMPopupModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(RAMPopupView(model: self.model))
    }

    public func loadCallback(_ value: RAM_Usage) {
        self.model.update(value)
    }

    public func processCallback(_ list: [TopProcess]) {
        self.model.processes = list
    }

    public func numberOfProcessesUpdated() {
        guard self.model.processSlots != self.numberOfProcesses else { return }
        self.model.processSlots = self.numberOfProcesses
        self.contentSizeChanged()
    }
}

// MARK: - View

private enum RAMColors {
    static let app = Color.blue
    static let wired = Color.orange
    static let compressed = Color.purple

    static func pressure(_ value: RAMPressure) -> Color {
        switch value {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

struct RAMPopupView: View {
    let model: RAMPopupModel

    var body: some View {
        PopupContainer {
            if let usage = self.model.usage {
                PopupSubtitle("\(PopupFormat.bytes(usage.total)) unified memory")
                HStack(alignment: .top, spacing: 0) {
                    PopupStat(caption: "used") {
                        UsageRing(value: usage.usage, segments: [
                            (usage.app / usage.total, RAMColors.app),
                            (usage.wired / usage.total, RAMColors.wired),
                            (usage.compressed / usage.total, RAMColors.compressed)
                        ], label: "Memory used")
                    }
                    PopupStat(caption: "pressure") {
                        HStack(spacing: 5) {
                            Circle().fill(RAMColors.pressure(usage.pressure.value)).frame(width: 8, height: 8)
                            Text(usage.pressure.percentage.map { "\($0)%" } ?? usage.pressure.value.rawValue.capitalized)
                        }
                    }
                    PopupStat(PopupFormat.bytes(usage.swap.used), caption: "swap used")
                }
            }

            PopupSection("History (2 min)") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("used", color: .accentColor, filled: true),
                    HistorySeries("pressure", color: .orange, dashed: true)
                ])
            }

            if let usage = self.model.usage {
                PopupSection("Details") {
                    VStack(spacing: 3) {
                        PopupDetailRow("Used", "\(PopupFormat.bytes(usage.used)) of \(PopupFormat.bytes(usage.total))")
                        RAMDetailRow(color: RAMColors.app, title: "App", value: usage.app)
                        RAMDetailRow(color: RAMColors.wired, title: "Wired", value: usage.wired)
                        RAMDetailRow(color: RAMColors.compressed, title: "Compressed", value: usage.compressed)
                        PopupDetailRow("Cached files", PopupFormat.bytes(usage.cache))
                        PopupDetailRow("Free", PopupFormat.bytes(usage.free))
                        PopupDetailRow("Swap", usage.swap.total > 0 ? "\(PopupFormat.bytes(usage.swap.used)) of \(PopupFormat.bytes(usage.swap.total))" : "Not in use")
                    }
                }
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots, value: { PopupFormat.bytes($0.usage) })
                }
            }
        }
    }
}

private struct RAMDetailRow: View {
    let color: Color
    let title: String
    let value: Double

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(self.color).frame(width: 7, height: 7)
            Text(self.title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(PopupFormat.bytes(self.value)).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}
