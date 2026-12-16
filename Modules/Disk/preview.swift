import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the settings preview shows: the startup disk in detail, the other mounted disks, and
// processes. Fed by the module even while the preview is closed.
@Observable
final class DiskPreviewModel {
    var drives: [drive] = []
    var smart: smart_t?
    var activity: drive?
    var processes: [Disk_process] = []
    var processSlots: Int
    var history = RawHistory(capacity: 600)
    var base: DataSizeBase = .byte
    var speedUnit: String = NetworkSpeedUnitAuto

    // The disk SystemKit reports as the startup disk, matched to a reader's drive.
    let mainID: String?

    init(processSlots: Int, mainID: String?) {
        self.processSlots = processSlots
        self.mainID = mainID
    }

    func main(of drives: [drive]) -> drive? {
        drives.first(where: { $0.uuid == self.mainID }) ?? drives.first(where: { $0.root })
    }

    var mainDrive: drive? { self.main(of: self.drives) }

    var others: [drive] {
        let main = self.mainDrive
        return self.drives.filter { $0.uuid != main?.uuid }
    }

    func activity(_ disks: Disks, at date: Date = Date()) {
        guard let update = self.main(of: disks.array) else { return }
        self.activity = update
        self.history.append([Double(update.activity.read), Double(update.activity.write)], at: date)
    }

    func speed(_ bytes: Int64) -> String {
        Units(bytes: bytes).getReadableSpeed(base: self.base, unit: self.speedUnit)
    }
}

// MARK: - Host

internal class Preview: SwiftUIPreview {
    private let model: DiskPreviewModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.module.stringValue)_processes", defaultValue: 5)
    }

    public init(_ module: ModuleType) {
        self.model = DiskPreviewModel(processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 5),
                                      mainID: SystemKit.shared.device.info.disk?.first?.id)
        super.init(type: module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(DiskPreviewView(model: self.model, module: self.module.stringValue))
    }

    public func numberOfProcessesUpdated() {
        self.model.processSlots = self.numberOfProcesses
    }

    public func processCallback(_ list: [Disk_process]?) {
        guard let list else { return }
        self.model.processes = list
    }

    internal func capacityCallback(_ value: Disks) {
        self.model.drives = value.array
    }

    internal func smartCallback(_ value: Disks) {
        self.model.smart = self.model.main(of: value.array)?.smart
    }

    internal func activityCallback(_ value: Disks) {
        let title = self.module.stringValue
        self.model.base = DataSizeBase(rawValue: Store.shared.string(key: "\(title)_base", defaultValue: DataSizeBase.byte.rawValue)) ?? .byte
        self.model.speedUnit = networkSpeedUnit(from: Store.shared.string(key: "\(title)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
        self.model.activity(value)
    }
}

// MARK: - View

struct DiskPreviewView: View {
    let model: DiskPreviewModel
    let module: String

    private func color(_ key: String, _ fallback: SColor) -> Color {
        let color = SColor.fromString(Store.shared.string(key: "\(self.module)_\(key)", defaultValue: fallback.key)).additional as? NSColor
        return Color(nsColor: color ?? fallback.additional as? NSColor ?? .systemBlue)
    }

    var body: some View {
        let read = self.color("readColor", .secondBlue)
        let write = self.color("writeColor", .secondRed)
        let main = self.model.mainDrive

        VStack(spacing: Constants.Settings.margin) {
            PreviewSection {
                HStack(spacing: 16) {
                    PreviewRing(value: main?.percentage ?? 0, label: "Disk usage")
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            DiskOpenButton(name: main?.mediaName ?? SystemKit.shared.device.info.disk?.first?.name ?? localizedString("Unknown"), path: main?.path)
                                .font(.system(size: 13, weight: .medium))
                            ActivityDot(active: (self.model.activity?.activity.read ?? 0) > 0, color: read, help: "Read")
                            ActivityDot(active: (self.model.activity?.activity.write ?? 0) > 0, color: write, help: "Write")
                            Spacer()
                            Text(DiskPreviewView.subtitle(main)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        PreviewCapsule(value: main?.percentage ?? 0, color: .accentColor, height: 9)
                        HStack {
                            PreviewLegendValue(color: .accentColor, title: "Used", value: main.map { DiskSize($0.size - $0.free).getReadableMemory() } ?? "–")
                            Spacer()
                            PreviewLegendValue(color: .secondary.opacity(0.3), title: "Free", value: main.map { DiskSize($0.free).getReadableMemory() } ?? "–")
                        }
                    }
                }
            }

            if !self.model.others.isEmpty {
                PreviewSection("All disks", subtitle: "\(self.model.drives.count) \(localizedString("mounted")) · \(self.model.drives.filter(\.removable).count) \(localizedString("removable"))") {
                    ForEach(self.model.others, id: \.uuid) { drive in
                        HStack(spacing: 12) {
                            DiskOpenButton(name: drive.mediaName, path: drive.path)
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 160, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(DiskSize(drive.free).getReadableMemory()) \(localizedString("free of")) \(DiskSize(drive.size).getReadableMemory())")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                PreviewCapsule(value: drive.percentage, color: .accentColor)
                            }
                            Text(drive.fileSystem.uppercased()).font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 50, alignment: .trailing)
                        }
                    }
                }
            }

            PreviewSection("Read / Write history") {
                PopupHistoryChart(self.model.history.scaled, series: [
                    HistorySeries("read", color: read, filled: true),
                    HistorySeries("write", color: write)
                ], note: self.model.history.peak > 0 ? "peak \(self.model.speed(Int64(self.model.history.peak)))" : nil,
                   percentAxis: false, height: 120)
            }

            HStack(alignment: .top, spacing: Constants.Settings.margin) {
                PreviewSection("Details") {
                    let activity = self.model.activity?.activity
                    PopupDetailRow(localizedString("Read"), self.model.speed(activity?.read ?? 0))
                    PopupDetailRow(localizedString("Write"), self.model.speed(activity?.write ?? 0))
                    PopupDetailRow(localizedString("Total read"), Units(bytes: activity?.readBytes ?? 0).getReadableMemory())
                    PopupDetailRow(localizedString("Total written"), Units(bytes: activity?.writeBytes ?? 0).getReadableMemory())
                    PopupDetailRow(localizedString("Model"), DiskPreviewView.known(main?.model))
                    PopupDetailRow(localizedString("Connection type"), DiskPreviewView.known(main?.connectionType))
                    PopupDetailRow(localizedString("BSD name"), DiskPreviewView.known(main?.BSDName))
                    PopupDetailRow(localizedString("Encrypted"), localizedString(main?.encrypted == true ? "Yes" : "No"))
                    PopupDetailRow(localizedString("Writable"), localizedString(main?.writable == false ? "No" : "Yes"))
                }
                PreviewSection("SMART") {
                    if let smart = self.model.smart {
                        DiskSMARTRows(smart: smart)
                    } else {
                        Text(localizedString("Unavailable")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }

            if self.model.processSlots > 0 {
                PreviewSection("Top processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots,
                                     value: { self.model.speed(Int64($0.write)) + " w" },
                                     secondary: { self.model.speed(Int64($0.read)) + " r" })
                }
            }
        }
    }

    private static func subtitle(_ drive: drive?) -> String {
        guard let drive else { return "" }
        return "\(drive.fileSystem.uppercased()) · \(DiskSize(drive.size).getReadableMemory())"
    }

    private static func known(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return localizedString("Unknown") }
        return value
    }
}

private struct DiskSMARTRows: View {
    let smart: smart_t

    var body: some View {
        let warnings = self.smart.criticalWarning.map(smartCriticalWarnings)
        PopupDetailRow(localizedString("Total read"), Units(bytes: self.smart.totalRead).getReadableMemory())
        PopupDetailRow(localizedString("Total written"), Units(bytes: self.smart.totalWritten).getReadableMemory())
        PopupDetailRow(localizedString("Temperature"), temperature(Double(self.smart.temperature)))
        PopupDetailRow(localizedString("Health"), "\(self.smart.life)%")
        PopupDetailRow(localizedString("Power cycles"), "\(self.smart.powerCycles)")
        PopupDetailRow(localizedString("Power on hours"), "\(self.smart.powerOnHours)")
        DiskAlertRow(title: "Critical warning",
                     value: warnings.map { $0.isEmpty ? localizedString("None") : $0.joined(separator: ", ") } ?? localizedString("Unavailable"),
                     alert: warnings.map { !$0.isEmpty } ?? false)
        DiskAlertRow(title: "Available spare",
                     value: self.smart.availableSpare.map { "\($0)%" } ?? localizedString("Unavailable"),
                     alert: self.smart.availableSpare.flatMap { spare in self.smart.spareThreshold.map { spare < $0 } } ?? false)
        PopupDetailRow(localizedString("Unsafe shutdowns"), self.smart.unsafeShutdowns.map { "\($0)" } ?? localizedString("Unavailable"))
        DiskAlertRow(title: "Media errors",
                     value: self.smart.mediaErrors.map { "\($0)" } ?? localizedString("Unavailable"),
                     alert: (self.smart.mediaErrors ?? 0) > 0)
    }
}

// A detail row whose value turns red when something is wrong.
private struct DiskAlertRow: View {
    let title: String
    let value: String
    let alert: Bool

    var body: some View {
        HStack {
            Text(localizedString(self.title)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(self.value).monospacedDigit().lineLimit(1).foregroundStyle(self.alert ? Color.red : Color.primary)
        }
        .font(.system(size: 11))
    }
}

// The disk's name; click to show it in Finder.
private struct DiskOpenButton: View {
    let name: String
    let path: URL?

    var body: some View {
        Button {
            guard let path = self.path, let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Finder") else { return }
            NSWorkspace.shared.open([path], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        } label: {
            Text(self.name).lineLimit(1).truncationMode(.tail)
        }
        .buttonStyle(.plain)
        .help(self.name)
    }
}

// Lit while the disk is reading or writing.
private struct ActivityDot: View {
    let active: Bool
    let color: Color
    let help: String

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(self.active ? self.color : Color.secondary.opacity(0.3))
            .frame(width: 9, height: 9)
            .help(localizedString(self.help))
    }
}
