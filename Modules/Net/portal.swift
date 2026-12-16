import Cocoa
import SwiftUI
import Kit

@Observable
final class NetworkPortalModel {
    static let historyLength = 120

    var usage: Network_Usage?
    var rates: [(date: Date, first: Double, second: Double)] = []

    func update(_ usage: Network_Usage, at date: Date = Date()) {
        self.usage = usage
        self.rates.append((date, Double(usage.bandwidth.download), Double(usage.bandwidth.upload)))
        if self.rates.count > NetworkPortalModel.historyLength {
            self.rates.removeFirst(self.rates.count - NetworkPortalModel.historyLength)
        }
    }
}

// Dashboard tile: upload and download rates with a two-minute chart, and the local IP.
public class Portal: SwiftUIPortal {
    private let model = NetworkPortalModel()

    public override func makeView() -> AnyView {
        AnyView(NetworkPortalView(model: self.model, name: self.name))
    }

    public func usageCallback(_ value: Network_Usage) {
        self.model.update(value)
    }
}

struct NetworkPortalView: View {
    let model: NetworkPortalModel
    let name: String

    private var speed: (Int64) -> String {
        let base = DataSizeBase(rawValue: Store.shared.string(key: "\(self.name)_base", defaultValue: "byte")) ?? .byte
        let unit = networkSpeedUnit(from: Store.shared.string(key: "\(self.name)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
        return { Units(bytes: $0).getReadableSpeed(base: base, unit: unit) }
    }

    private var localIP: String {
        if let v4 = self.model.usage?.laddr.v4, !v4.isEmpty { return v4 }
        if let v6 = self.model.usage?.laddr.v6, !v6.isEmpty { return v6 }
        return localizedString("Unknown")
    }

    var body: some View {
        let download = portalColor("\(self.name)_downloadColor", .secondBlue)
        let upload = portalColor("\(self.name)_uploadColor", .secondRed)
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(spacing: 3) {
                    PortalColorRow(color: upload, "Uploading", self.speed(self.model.usage?.bandwidth.upload ?? 0))
                    PortalColorRow(color: download, "Downloading", self.speed(self.model.usage?.bandwidth.download ?? 0))
                }
                PortalRateChart(self.model.rates, first: download, second: upload)
            }
            HStack {
                Text(localizedString("Local IP")).foregroundStyle(.secondary)
                Spacer()
                Text(self.localIP).monospacedDigit().textSelection(.enabled)
            }
            .font(.system(size: 11))
        }
    }
}
