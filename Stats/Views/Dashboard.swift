import Cocoa
import SwiftUI
import Kit

// The settings window's "Dashboard" page: this Mac's hardware and uptime.
class Dashboard: NSStackView {
    private let model = DashboardModel()

    init() {
        super.init(frame: NSRect.zero)
        self.orientation = .vertical
        self.alignment = .leading
        let host = NSHostingView(rootView: ScrollView {
            DashboardView(model: self.model)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Constants.Settings.margin)
                .padding(.bottom, Constants.Settings.margin)
        })
        host.sizingOptions = [] // fills the page; a scroll view's ideal size must not limit the window
        self.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true

        NotificationCenter.default.addObserver(self, selector: #selector(self.windowOpens), name: .openModuleSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.windowOpens), name: .toggleSettings, object: nil)
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self, name: .openModuleSettings, object: nil)
        NotificationCenter.default.removeObserver(self, name: .toggleSettings, object: nil)
    }

    @objc private func windowOpens(_ notification: Notification) {
        guard let moduleName = notification.userInfo?["module"] as? String, moduleName == "Dashboard" || moduleName == "Combined modules" else { return }
        self.model.now = Date()
    }
}

@Observable
final class DashboardModel {
    var now = Date()
}

private struct DashboardView: View {
    let model: DashboardModel
    private let device = SystemKit.shared.device

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            VStack(spacing: 4) {
                Image(nsImage: self.device.model.icon).resizable().scaledToFit().frame(width: 140, height: 140)
                Text(self.device.model.name).font(.system(size: 17, weight: .semibold)).help(self.device.model.id)
                Text("macOS \(self.device.os?.name ?? localizedString("Unknown")) (\(self.device.os?.version.getFullVersion() ?? ""))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .help(self.device.os?.build ?? localizedString("Unknown"))
            }
            .textSelection(.enabled)
            .padding(.vertical, 12)

            SettingsSection {
                InfoRow("Processor", DashboardText.processor(self.device.info.cpu))
                InfoRow("Memory", DashboardText.memory(self.device.info.ram))
                InfoRow("Graphics", DashboardText.graphics(self.device.info.gpu))
                InfoRow("Disks", DashboardText.disks(self.device.info.disk))
                InfoRow("Display", DashboardText.displays(SystemKit.shared.displays))
            }
            SettingsSection {
                InfoRow("Model identifier", self.device.model.id)
                InfoRow("Serial number", self.device.serialNumber ?? localizedString("Unknown"))
            }
            SettingsSection {
                InfoRow("Uptime", DashboardText.uptime(since: self.device.bootDate, now: self.model.now))
            }
        }
    }
}

private struct InfoRow: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(localizedString(self.title))
            Spacer(minLength: 12)
            Text(self.value).multilineTextAlignment(.trailing).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

// Each value as the lines the dashboard shows.
enum DashboardText {
    static func processor(_ cpu: cpu_s?) -> String {
        guard let cpu else { return localizedString("Unknown") }
        var lines: [String] = []
        if let name = cpu.name { lines.append(name) }
        let counts = [
            cpu.physicalCores.map { localizedString("Number of cores", "\($0)") },
            cpu.logicalCores.map { localizedString("Number of threads", "\($0)") }
        ].compactMap { $0 }
        if !counts.isEmpty { lines.append(counts.joined(separator: ", ")) }
        lines += [
            cpu.eCores.map { localizedString("Number of e-cores", "\($0)") },
            cpu.pCores.map { localizedString("Number of p-cores", "\($0)") },
            cpu.sCores.map { localizedString("Number of s-cores", "\($0)") }
        ].compactMap { $0 }
        return lines.isEmpty ? localizedString("Unknown") : lines.joined(separator: "\n")
    }

    static func memory(_ ram: ram_s?) -> String {
        guard let dimms = ram?.dimms, !dimms.isEmpty else { return localizedString("Unknown") }
        return dimms.map { dimm in
            var parts = [dimm.size, dimm.speed, dimm.type].compactMap { $0 }
            let slot = [dimm.bank.map { "slot \($0)" }, dimm.channel.map { "ch \($0)" }].compactMap { $0 }
            if !slot.isEmpty { parts.append("(\(slot.joined(separator: "/")))") }
            return parts.joined(separator: " ")
        }.joined(separator: "\n")
    }

    static func graphics(_ gpus: [gpu_s]?) -> String {
        guard let gpus, !gpus.isEmpty else { return localizedString("Unknown") }
        return gpus.map { gpu in
            let details = [gpu.cores.map { localizedString("Number of cores", "\($0)") }, gpu.vram].compactMap { $0 }
            let name = gpu.name ?? localizedString("Unknown")
            return details.isEmpty ? name : "\(name) (\(details.joined(separator: ", ")))"
        }.joined(separator: "\n")
    }

    static func disks(_ disks: [disk_s]?) -> String {
        guard let disks, !disks.isEmpty else { return localizedString("Unknown") }
        return disks.map { disk in
            let name = disk.name ?? localizedString("Unknown")
            return disk.size.map { "\(name) (\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)))" } ?? name
        }.joined(separator: "\n")
    }

    static func displays(_ displays: [display_s]?) -> String {
        guard let displays, !displays.isEmpty else { return localizedString("Unknown") }
        return displays.map { display in
            var line = display.name ?? localizedString("Unknown")
            if let size = display.size {
                line += " (\(String(format: "%.1f", size).replacingOccurrences(of: ".0", with: ""))\")"
            }
            let details = [
                display.resolution.map { "\(Int($0.width))x\(Int($0.height))" },
                display.refreshRate.map { String(format: "%.0fHz", $0) }
            ].compactMap { $0 }
            if !details.isEmpty { line += "\n" + details.joined(separator: ", ") }
            return line
        }.joined(separator: "\n")
    }

    static func uptime(since boot: Date?, now: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        return boot.flatMap { formatter.string(from: $0, to: now) } ?? localizedString("Unknown")
    }
}
