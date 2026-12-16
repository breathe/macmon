import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the settings preview shows. Fed by the module even while the preview is closed.
@Observable
final class RAMPreviewModel {
    var usage: RAM_Usage?
    var processes: [TopProcess] = []
    var processSlots: Int
    var history = HistoryBuffer(capacity: 600)
    var swap = RawHistory(capacity: 600)

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ usage: RAM_Usage, at date: Date = Date()) {
        self.usage = usage
        // Pressure as a share: the kernel's percentage when there is one, else the level (1, 2, 4) of 4.
        let pressure = usage.pressure.percentage.map { Double($0) / 100 } ?? Double(usage.pressure.level) / 4
        self.history.append([usage.usage, pressure], at: date)
        self.swap.append([usage.swap.used], at: date)
    }
}

// MARK: - Host

internal class Preview: SwiftUIPreview {
    private let model: RAMPreviewModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }

    public init(_ module: ModuleType) {
        self.model = RAMPreviewModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(type: module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(RAMPreviewView(model: self.model, module: self.module.stringValue))
    }

    public func numberOfProcessesUpdated() {
        self.model.processSlots = self.numberOfProcesses
    }

    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        self.model.processes = list
    }

    public func loadCallback(_ value: RAM_Usage) {
        self.model.update(value)
    }
}

// MARK: - View

struct RAMPreviewView: View {
    let model: RAMPreviewModel
    let module: String

    // The colors chosen for the module's widgets.
    private func color(_ key: String, _ fallback: SColor) -> Color {
        let color = SColor.fromString(Store.shared.string(key: "\(self.module)_\(key)", defaultValue: fallback.key)).additional as? NSColor
        return Color(nsColor: color ?? fallback.additional as? NSColor ?? .systemBlue)
    }

    private static func pressureColor(_ value: RAMPressure) -> Color {
        switch value {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        let app = self.color("appColor", .secondBlue)
        let wired = self.color("wiredColor", .secondOrange)
        let compressed = self.color("compressedColor", .pink)
        let free = self.color("freeColor", .lightGray)
        let usage = self.model.usage
        let total = max(usage?.total ?? 1, 1)

        VStack(spacing: Constants.Settings.margin) {
            PreviewSection {
                HStack(spacing: 16) {
                    PreviewRing(value: usage?.usage ?? 0, segments: [
                        ((usage?.app ?? 0) / total, app),
                        ((usage?.wired ?? 0) / total, wired),
                        ((usage?.compressed ?? 0) / total, compressed)
                    ], label: "Memory usage")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(localizedString("Used")): \(PopupFormat.bytes(usage?.used ?? 0))").font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text("\(localizedString("Total")): \(PopupFormat.bytes(Double(ProcessInfo.processInfo.physicalMemory)))")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        PreviewCapsule(parts: [
                            ((usage?.app ?? 0) / total, app),
                            ((usage?.wired ?? 0) / total, wired),
                            ((usage?.compressed ?? 0) / total, compressed)
                        ], height: 9)
                        HStack {
                            PreviewLegendValue(color: app, title: "App", value: PopupFormat.bytes(usage?.app ?? 0))
                            Spacer()
                            PreviewLegendValue(color: wired, title: "Wired", value: PopupFormat.bytes(usage?.wired ?? 0))
                            Spacer()
                            PreviewLegendValue(color: compressed, title: "Compressed", value: PopupFormat.bytes(usage?.compressed ?? 0))
                            Spacer()
                            PreviewLegendValue(color: free, title: "Free", value: PopupFormat.bytes(usage?.free ?? 0))
                        }
                    }
                }
            }

            PreviewSection("Usage history") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("used", color: .accentColor, filled: true),
                    HistorySeries("pressure", color: .orange, dashed: true)
                ], height: 120)
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Memory pressure") {
                    if let pressure = usage?.pressure {
                        HStack(spacing: 6) {
                            Circle().fill(RAMPreviewView.pressureColor(pressure.value)).frame(width: 9, height: 9)
                            Text(localizedString(pressure.value.rawValue.capitalized)).font(.system(size: 13, weight: .medium))
                            Spacer()
                            if let percentage = pressure.percentage {
                                Text("\(percentage)%").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                    PopupDetailRow(localizedString("Cached files"), PopupFormat.bytes(usage?.cache ?? 0))
                    PopupDetailRow(localizedString("Active"), PopupFormat.bytes(usage?.active ?? 0))
                    PopupDetailRow(localizedString("Inactive"), PopupFormat.bytes(usage?.inactive ?? 0))
                }
                PreviewSection("Swap") {
                    HStack {
                        Text(PopupFormat.bytes(usage?.swap.used ?? 0)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        Spacer()
                        Text(usage.map { $0.swap.total > 0 ? "of \(PopupFormat.bytes($0.swap.total))" : localizedString("Not in use") } ?? "")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    PopupHistoryChart(self.model.swap.scaled, series: [HistorySeries("used", color: .purple, filled: true)],
                                      note: self.model.swap.peak > 0 ? "peak \(PopupFormat.bytes(self.model.swap.peak))" : nil,
                                      percentAxis: false, height: 60)
                }
            }

            if self.model.processSlots > 0 {
                PreviewSection("Top processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots, value: { PopupFormat.bytes($0.usage) })
                }
            }
        }
    }
}
