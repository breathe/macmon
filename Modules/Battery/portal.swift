import Cocoa
import SwiftUI
import Kit

@Observable
final class BatteryPortalModel {
    var usage: Battery_Usage?
}

// Dashboard tile: a battery drawn at its charge, with level, status and health.
internal class Portal: SwiftUIPortal {
    private let model = BatteryPortalModel()

    override func makeView() -> AnyView {
        AnyView(BatteryPortalView(model: self.model))
    }

    public func loadCallback(_ value: Battery_Usage) {
        self.model.usage = value
    }
}

struct BatteryPortalView: View {
    let model: BatteryPortalModel

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            BatteryGlyph(level: abs(self.model.usage?.level ?? 0),
                         charging: self.model.usage?.isCharging ?? false,
                         connected: !(self.model.usage?.isBatteryPowered ?? true))
                .frame(width: 64, height: 30)
                .frame(maxWidth: .infinity)
            VStack(spacing: 4) {
                PopupDetailRow(localizedString("Level"), self.model.usage.map { "\(Int((abs($0.level) * 100).rounded()))%" } ?? "-")
                HStack {
                    Text(localizedString("Status")).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let usage = self.model.usage {
                        let status = BatteryStatusText(usage)
                        Text(localizedString(status.text)).foregroundStyle(status.color)
                    } else {
                        Text("-")
                    }
                }
                .font(.system(size: 11))
                PopupDetailRow(localizedString("Health"), self.model.usage.map { "\($0.health)%" } ?? "-")
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// A battery outline filled to `level`, with a bolt while charging or a plug while connected.
private struct BatteryGlyph: View {
    let level: Double
    let charging: Bool
    let connected: Bool

    private var fill: Color {
        if self.charging { return .green }
        return self.level <= 0.15 ? .red : .primary
    }

    var body: some View {
        GeometryReader { geometry in
            let tip: CGFloat = 4
            let width = geometry.size.width - tip - 1
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).stroke(.secondary, lineWidth: 1.5)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(self.fill.opacity(0.8))
                        .frame(width: max(0, (width - 6) * min(max(self.level, 0), 1)))
                        .padding(3)
                    if self.charging || self.connected {
                        Image(systemName: self.charging ? "bolt.fill" : "powerplug.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(radius: 1)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(width: width)
                RoundedRectangle(cornerRadius: 1.5).fill(.secondary)
                    .frame(width: tip, height: geometry.size.height * 0.4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Battery")
        .accessibilityValue("\(Int((self.level * 100).rounded())) percent")
    }
}
