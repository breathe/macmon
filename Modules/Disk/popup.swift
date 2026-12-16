import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Capacity, activity and SMART arrive from separate readers and are merged
// per drive (by BSD name). Updated even while the popup is closed so histories are ready.
@Observable
final class DiskPopupModel {
    var drives: [drive] = []
    var histories: [String: HistoryBuffer] = [:]
    var peaks: [String: Double] = [:]
    var processes: [Disk_process] = []
    var processSlots: Int

    init(processSlots: Int) {
        self.processSlots = processSlots
    }

    func capacity(_ disks: Disks) {
        self.drives = disks.array.map { incoming in
            var d = incoming
            if let existing = self.drives.first(where: { $0.BSDName == d.BSDName }) {
                d.activity = existing.activity
                d.smart = d.smart ?? existing.smart
            }
            return d
        }
    }

    func activity(_ disks: Disks, at date: Date = Date()) {
        for incoming in disks.array {
            if let index = self.drives.firstIndex(where: { $0.BSDName == incoming.BSDName }) {
                self.drives[index].activity = incoming.activity
            } else {
                self.drives.append(incoming)
            }
            let key = incoming.BSDName
            let read = Double(incoming.activity.read), write = Double(incoming.activity.write)
            // Rates are drawn relative to the busiest moment in the window.
            let peak = max(self.peaks[key] ?? 0, read, write)
            self.peaks[key] = peak
            self.histories[key, default: HistoryBuffer()].append([peak > 0 ? read / peak : 0, peak > 0 ? write / peak : 0], at: date)
        }
    }

    func smart(_ disks: Disks) {
        for incoming in disks.array {
            if let index = self.drives.firstIndex(where: { $0.BSDName == incoming.BSDName }) {
                self.drives[index].smart = incoming.smart
            }
        }
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: DiskPopupModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }

    public override init(_ module: ModuleType) {
        self.model = DiskPopupModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8))
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(DiskPopupView(model: self.model))
    }

    internal func capacityCallback(_ value: Disks) {
        let count = self.visibleCount
        self.model.capacity(value)
        if count != self.visibleCount { self.contentSizeChanged() }
    }

    internal func activityCallback(_ value: Disks) {
        self.model.activity(value)
    }

    internal func smartCallback(_ value: Disks) {
        self.model.smart(value)
    }

    internal func processCallback(_ list: [Disk_process]) {
        self.model.processes = list
    }

    internal func numberOfProcessesUpdated() {
        guard self.model.processSlots != self.numberOfProcesses else { return }
        self.model.processSlots = self.numberOfProcesses
        self.contentSizeChanged()
    }

    private var visibleCount: Int {
        self.model.drives.filter(\.popupState).count
    }
}

// MARK: - View

private enum DiskColors {
    static let read = Color.blue
    static let write = Color.red
}

struct DiskPopupView: View {
    let model: DiskPopupModel

    var body: some View {
        PopupContainer {
            ForEach(self.model.drives.filter(\.popupState), id: \.BSDName) { drive in
                DiskSection(drive: drive, history: self.model.histories[drive.BSDName] ?? HistoryBuffer(), peak: self.model.peaks[drive.BSDName] ?? 0)
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { DiskSection.speed(Int64($0.write)) + " w" },
                                     secondary: { DiskSection.speed(Int64($0.read)) + " r" })
                }
            }
        }
    }
}

private struct DiskSection: View {
    let drive: drive
    let history: HistoryBuffer
    let peak: Double

    var body: some View {
        PopupSection(self.drive.mediaName.isEmpty ? self.drive.BSDName : self.drive.mediaName) {
            VStack(alignment: .leading, spacing: 6) {
                if !self.subtitle.isEmpty {
                    PopupSubtitle(self.subtitle)
                }

                // Used space
                VStack(alignment: .leading, spacing: 3) {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(Color.accentColor).frame(width: geometry.size.width * min(max(self.drive.percentage, 0), 1))
                        }
                    }
                    .frame(height: 6)
                    PopupDetailRow("Used", "\(DiskSize(self.drive.size - self.drive.free).getReadableMemory()) of \(DiskSize(self.drive.size).getReadableMemory()) · \(PopupFormat.percent(self.drive.percentage))")
                    PopupDetailRow("Free", DiskSize(self.drive.free).getReadableMemory())
                }

                HStack(alignment: .top, spacing: 0) {
                    PopupStat(DiskSection.speed(self.drive.activity.read), caption: "read")
                    PopupStat(DiskSection.speed(self.drive.activity.write), caption: "write")
                }

                PopupHistoryChart(self.history, series: [
                    HistorySeries("read", color: DiskColors.read, filled: true),
                    HistorySeries("write", color: DiskColors.write)
                ], note: self.peak > 0 ? "peak \(DiskSection.speed(Int64(self.peak)))" : nil, percentAxis: false)

                if let smart = self.drive.smart {
                    VStack(spacing: 3) {
                        if smart.temperature > 0 {
                            PopupDetailRow("Temperature", temperature(Double(smart.temperature)))
                        }
                        PopupDetailRow("Life remaining", "\(smart.life)%")
                        if smart.powerOnHours > 0 {
                            PopupDetailRow("Power-on hours", "\(smart.powerOnHours) h · \(smart.powerCycles) cycles")
                        }
                        if smart.totalWritten > 0 {
                            PopupDetailRow("Total written", DiskSize(smart.totalWritten).getReadableMemory())
                        }
                    }
                }
            }
        }
    }

    private var subtitle: String {
        [self.drive.model, self.drive.fileSystem.uppercased(), self.drive.connectionType]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func speed(_ bytesPerSecond: Int64) -> String {
        Units(bytes: bytesPerSecond).getReadableSpeed()
    }
}
