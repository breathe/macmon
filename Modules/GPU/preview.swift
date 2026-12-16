import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the settings preview shows. Fed by the module even while the preview is closed.
@Observable
final class GPUPreviewModel {
    var info: GPU_Info?
    var processes: [TopProcess] = []
    var processSlots: Int
    var utilization = HistoryBuffer(capacity: 600)
    var power = RawHistory(capacity: 600)
    var memory = RawHistory(capacity: 600)
    var fps = RawHistory(capacity: 600)

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func update(_ info: GPU_Info, at date: Date = Date()) {
        self.info = info
        self.utilization.append([info.utilization, info.renderUtilization, info.tilerUtilization], at: date)
        self.power.append([info.power, info.anePower], at: date)
        self.memory.append([info.memory], at: date)
        self.fps.append([info.fps], at: date)
    }
}

// MARK: - Host

internal class Preview: SwiftUIPreview {
    private let model: GPUPreviewModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 8)
    }

    public init(_ module: ModuleType) {
        self.model = GPUPreviewModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(type: module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(GPUPreviewView(model: self.model))
    }

    public func numberOfProcessesUpdated() {
        self.model.processSlots = self.numberOfProcesses
    }

    public func processCallback(_ list: [TopProcess]?) {
        guard let list else { return }
        self.model.processes = list
    }

    internal func loadCallback(_ value: GPU_Info) {
        self.model.update(value)
    }
}

// MARK: - View

struct GPUPreviewView: View {
    let model: GPUPreviewModel

    private var title: String {
        guard let info = self.model.info else { return localizedString("Unknown") }
        return info.cores.map { "\(info.model) (\($0) cores)" } ?? info.model
    }

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            PreviewSection {
                HStack(spacing: 16) {
                    PreviewRing(value: self.model.info?.utilization ?? 0, label: "GPU utilization")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(self.title).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(self.model.info?.fps.map { "\(Int($0)) FPS" } ?? "")
                                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 8) {
                                PreviewBar("Renderer utilization", value: self.model.info?.renderUtilization)
                                PreviewBar("Tiler utilization", value: self.model.info?.tilerUtilization)
                            }
                            VStack(spacing: 3) {
                                PopupDetailRow("GPU power", GPUPreviewView.watts(self.model.info?.power))
                                PopupDetailRow("ANE power", GPUPreviewView.watts(self.model.info?.anePower))
                                PopupDetailRow("Frequency", self.model.info?.frequency.map { "\(Int($0)) MHz" } ?? "n/a")
                            }
                        }
                    }
                }
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Utilization history") {
                    PopupHistoryChart(self.model.utilization, series: [
                        HistorySeries("GPU", color: .accentColor, filled: true),
                        HistorySeries("renderer", color: .purple),
                        HistorySeries("tiler", color: .orange, dashed: true)
                    ], height: 100)
                }
                PreviewSection("Power history") {
                    PopupHistoryChart(self.model.power.scaled, series: [
                        HistorySeries("GPU", color: .orange, filled: true),
                        HistorySeries("ANE", color: .pink, dashed: true)
                    ], note: self.peak(self.model.power) { GPUPreviewView.watts($0) }, percentAxis: false, height: 100)
                }
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Memory history") {
                    PopupHistoryChart(self.model.memory.scaled, series: [HistorySeries("in use", color: .blue, filled: true)],
                                      note: self.peak(self.model.memory) { PopupFormat.bytes($0) }, percentAxis: false, height: 100)
                }
                PreviewSection("FPS history") {
                    PopupHistoryChart(self.model.fps.scaled, series: [HistorySeries("frames", color: .green, filled: true)],
                                      note: self.peak(self.model.fps) { "\(Int($0)) fps" }, percentAxis: false, height: 100)
                }
            }

            if self.model.processSlots > 0 {
                PreviewSection("Top processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { String(format: "%.1f%%", $0.usage) },
                                     secondary: { $0.memory.map(PopupFormat.bytes) })
                }
            }
        }
    }

    private func peak(_ history: RawHistory, _ format: (Double) -> String) -> String? {
        let peak = history.peak
        return peak > 0 ? "peak \(format(peak))" : nil
    }

    private static func watts(_ value: Double?) -> String {
        value.map { String(format: "%.2f W", $0) } ?? "n/a"
    }
}
