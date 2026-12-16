import Cocoa
import SwiftUI
import Kit

@Observable
final class RAMPortalModel {
    var usage: RAM_Usage?
}

// Dashboard tile: memory used as a ring split into app, wired and compressed, with used, free,
// swap and pressure.
public class Portal: SwiftUIPortal {
    private let model = RAMPortalModel()

    public override func makeView() -> AnyView {
        AnyView(RAMPortalView(model: self.model, name: self.name))
    }

    internal func callback(_ value: RAM_Usage) {
        self.model.usage = value
    }
}

struct RAMPortalView: View {
    let model: RAMPortalModel
    let name: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let usage = self.model.usage, usage.total > 0 {
                PortalRing(value: usage.usage, segments: [
                    (usage.app / usage.total, portalColor("\(self.name)_appColor", .secondBlue)),
                    (usage.wired / usage.total, portalColor("\(self.name)_wiredColor", .secondOrange)),
                    (usage.compressed / usage.total, portalColor("\(self.name)_compressedColor", .pink))
                ], label: "Memory usage")
            } else {
                PortalRing(value: 0, label: "Memory usage")
            }
            VStack(spacing: 3) {
                PopupDetailRow(localizedString("Used"), self.model.usage.map { PopupFormat.bytes($0.used) } ?? "-")
                PopupDetailRow(localizedString("Free"), self.model.usage.map { PopupFormat.bytes($0.free) } ?? "-")
                PopupDetailRow("Swap", self.model.usage.map { PopupFormat.bytes($0.swap.used) } ?? "-")
                PopupDetailRow(localizedString("Pressure"), self.model.usage.map { localizedString($0.pressure.value.rawValue.capitalized) } ?? "-")
            }
        }
        .frame(maxHeight: .infinity)
    }
}
