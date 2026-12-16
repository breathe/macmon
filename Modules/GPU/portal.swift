import Cocoa
import SwiftUI
import Kit

@Observable
final class GPUPortalModel {
    var info: GPU_Info?
}

// Dashboard tile: utilization as a ring, with Neural Engine power and display frame rate.
public class Portal: SwiftUIPortal {
    private let model = GPUPortalModel()

    public override func makeView() -> AnyView {
        AnyView(GPUPortalView(model: self.model))
    }

    internal func callback(_ value: GPU_Info) {
        self.model.info = value
    }
}

struct GPUPortalView: View {
    let model: GPUPortalModel

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PortalRing(value: self.model.info?.utilization ?? 0, label: "GPU utilization")
            VStack(spacing: 4) {
                PopupDetailRow(localizedString("Usage"), self.model.info?.utilization.map { "\(Int(($0 * 100).rounded()))%" } ?? "-")
                PopupDetailRow("ANE", self.model.info?.anePower.map { String(format: "%.2f W", $0) } ?? "-")
                PopupDetailRow("FPS", self.model.info?.fps.map { "\(Int($0.rounded()))" } ?? "-")
            }
        }
        .frame(maxHeight: .infinity)
    }
}
