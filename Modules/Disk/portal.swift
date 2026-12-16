import Cocoa
import SwiftUI
import Kit

@Observable
final class DiskPortalModel {
    static let historyLength = 120

    var drive: drive?
    var read: Int64 = 0
    var write: Int64 = 0
    var rates: [(date: Date, first: Double, second: Double)] = []

    func activity(_ value: drive, at date: Date = Date()) {
        self.read = value.activity.read
        self.write = value.activity.write
        self.rates.append((date, Double(value.activity.read), Double(value.activity.write)))
        if self.rates.count > DiskPortalModel.historyLength {
            self.rates.removeFirst(self.rates.count - DiskPortalModel.historyLength)
        }
    }
}

// Dashboard tile: the selected disk's usage as a ring with name, used and free; read and write
// rates with a two-minute chart.
public class Portal: SwiftUIPortal {
    private let model = DiskPortalModel()

    public override func makeView() -> AnyView {
        AnyView(DiskPortalView(model: self.model, name: self.name))
    }

    internal func utilizationCallback(_ value: drive) {
        self.model.drive = value
    }

    internal func activityCallback(_ value: drive) {
        self.model.activity(value)
    }
}

struct DiskPortalView: View {
    let model: DiskPortalModel
    let name: String

    private var speed: (Int64) -> String {
        let base = DataSizeBase(rawValue: Store.shared.string(key: "\(ModuleType.disk.stringValue)_base", defaultValue: "byte")) ?? .byte
        let unit = networkSpeedUnit(from: Store.shared.string(key: "\(ModuleType.disk.stringValue)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
        return { Units(bytes: $0).getReadableSpeed(base: base, unit: unit) }
    }

    var body: some View {
        let read = portalColor("\(self.name)_readColor", .secondBlue)
        let write = portalColor("\(self.name)_writeColor", .secondRed)
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                PortalRing(value: self.model.drive?.percentage ?? 0, segments: [
                    (self.model.drive?.percentage ?? 0, portalColor("\(self.name)_valueColor", .secondBlue))
                ], label: "Disk usage")
                VStack(spacing: 3) {
                    PopupDetailRow(localizedString("Name"), self.model.drive?.mediaName ?? "-")
                    PopupDetailRow(localizedString("Used"), self.model.drive.map { DiskSize($0.size - $0.free).getReadableMemory() } ?? "-")
                    PopupDetailRow(localizedString("Free"), self.model.drive.map { DiskSize($0.free).getReadableMemory() } ?? "-")
                }
            }
            HStack(spacing: 12) {
                VStack(spacing: 3) {
                    PortalColorRow(color: write, "Write", self.speed(self.model.write))
                    PortalColorRow(color: read, "Read", self.speed(self.model.read))
                }
                PortalRateChart(self.model.rates, first: read, second: write)
            }
        }
    }
}
