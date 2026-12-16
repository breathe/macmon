import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so the history
// chart is already filled when it opens.
@Observable
final class GPUPopupModel {
    var info: GPU_Info?
    var history = HistoryBuffer()
    var processes: [TopProcess] = []
    var neural: [TopProcess] = []
    var processSlots: Int
    private var powers: [Double] = []

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    var peakPower: Double {
        self.powers.max() ?? 0
    }

    func update(_ info: GPU_Info, at date: Date = Date()) {
        self.info = info
        guard let busy = info.utilization else { return }
        if let power = info.power {
            self.powers.append(power)
            if self.powers.count > self.history.capacity { self.powers.removeFirst() }
        }
        // Power is drawn relative to its peak in the window.
        let peak = self.peakPower
        self.history.append([busy, info.power.map { peak > 0 ? $0 / peak : 0 }], at: date)
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: GPUPopupModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }

    public override init(_ module: ModuleType) {
        self.model = GPUPopupModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(GPUPopupView(model: self.model))
    }

    public func loadCallback(_ value: GPU_Info) {
        self.model.update(value)
    }

    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        self.model.processes = list
    }

    public func neuralCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        let resize = list.count != self.model.neural.count
        self.model.neural = list
        if resize { self.contentSizeChanged() }
    }

    public func numberOfProcessesUpdated() {
        guard self.model.processSlots != self.numberOfProcesses else { return }
        self.model.processSlots = self.numberOfProcesses
        self.contentSizeChanged()
    }
}

// MARK: - View

struct GPUPopupView: View {
    let model: GPUPopupModel

    var body: some View {
        PopupContainer {
            if let info = self.model.info {
                PopupSubtitle(info.cores.map { "\(info.model) · \($0)-core GPU" } ?? info.model)
                HStack(alignment: .top, spacing: 0) {
                    PopupStat(caption: "usage") { UsageRing(value: info.utilization ?? 0, label: "GPU usage") }
                    // The power manager's limit sits under the power actually drawn, like max MHz under MHz.
                    PopupStat(info.power.map { String(format: "%.1f", $0) } ?? "—", caption: info.powerTarget.map { "W · limit \($0)" } ?? "W")
                    PopupStat(info.frequency.map { "\(Int($0.rounded()))" } ?? "—", caption: info.frequencyMax.map { "MHz of \(Int($0))" } ?? "MHz")
                }
            }

            PopupSection("History (2 min)") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("usage", color: .accentColor, filled: true),
                    HistorySeries("power", color: .orange, dashed: true)
                ], legend: ["usage", self.model.peakPower > 0 ? String(format: "power (peak %.1f W)", self.model.peakPower) : "power"])
            }

            if let info = self.model.info {
                PopupSection("Details") {
                    GPUDetails(info: info)
                }
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { String(format: "%.1f%%", $0.usage) },
                                     secondary: { $0.memory.map(PopupFormat.bytes) })
                }
            }

            if !self.model.neural.isEmpty {
                PopupSection("Neural Engine memory") {
                    PopupProcessList(self.model.neural, slots: self.model.neural.count, value: { PopupFormat.bytes($0.usage) })
                }
            }
        }
    }
}

private struct GPUDetails: View {
    let info: GPU_Info

    var body: some View {
        VStack(spacing: 3) {
            if let residency = self.info.activeResidency {
                PopupDetailRow("Powered on", PopupFormat.percent(residency))
            }
            if let render = self.info.renderUtilization, let tiler = self.info.tilerUtilization {
                PopupDetailRow("Render · Tiler", "\(PopupFormat.percent(render)) · \(PopupFormat.percent(tiler))")
            }
            if let memory = self.info.memory {
                PopupDetailRow("Memory", PopupFormat.bytes(memory) + (self.info.memoryAllocated.map { " (\(PopupFormat.bytes($0)) alloc)" } ?? ""))
            }
            if let fps = self.info.fps {
                PopupDetailRow("Frame rate", "\(Int(fps.rounded())) fps")
            }
            if let ane = self.info.anePower {
                PopupDetailRow("Neural Engine", String(format: "%.2f W", ane))
            }
            PopupDetailRow("Thermal", self.thermal)
        }
    }

    private var thermal: String {
        let base = PopupFormat.thermal(self.info.thermalState)
        guard let throttled = self.info.throttled else { return base }
        return throttled > 0 ? "\(base) · throttled \(PopupFormat.percent(throttled))" : "\(base) · not throttled"
    }
}
