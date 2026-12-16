import Cocoa
import SwiftUI
import Kit

@Observable
final class CPUPortalModel {
    var load: CPU_Load?
}

// Dashboard tile: total load (system and user) as a ring, idle and per-cluster load, and one
// column per core colored by core type.
public class Portal: SwiftUIPortal {
    private let model = CPUPortalModel()

    public override func makeView() -> AnyView {
        AnyView(CPUPortalView(model: self.model, name: self.name))
    }

    internal func callback(_ value: CPU_Load) {
        self.model.load = value
    }
}

struct CPUPortalView: View {
    let model: CPUPortalModel
    let name: String

    private var cpu: cpu_s? { SystemKit.shared.device.info.cpu }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                PortalRing(value: self.model.load?.totalUsage ?? 0, segments: [
                    (self.model.load?.systemLoad ?? 0, portalColor("\(self.name)_systemColor", .secondRed)),
                    (self.model.load?.userLoad ?? 0, portalColor("\(self.name)_userColor", .secondBlue))
                ], label: "CPU usage")
                VStack(spacing: 3) {
                    PopupDetailRow(localizedString("Usage"), CPUPortalView.percent(self.model.load?.totalUsage))
                    PopupDetailRow(localizedString("Idle"), CPUPortalView.percent(self.model.load?.idleLoad))
                    if self.cpu?.eCores != nil {
                        PortalColorRow(color: portalColor("\(self.name)_eCoresColor", .teal), "E-cores", CPUPortalView.percent(self.model.load?.usageECores))
                    }
                    if self.cpu?.pCores != nil {
                        PortalColorRow(color: portalColor("\(self.name)_pCoresColor", .indigo), "P-cores", CPUPortalView.percent(self.model.load?.usagePCores))
                    }
                    if self.cpu?.sCores != nil {
                        PortalColorRow(color: portalColor("\(self.name)_sCoresColor", .orange), "S-cores", CPUPortalView.percent(self.model.load?.usageSCores))
                    }
                }
            }
            CPUCoreColumns(usage: self.model.load?.usagePerCore ?? [], cores: self.cpu?.cores ?? [], name: self.name)
                .frame(height: 22)
        }
    }

    static func percent(_ value: Double?) -> String {
        value.map { "\(Int(($0 * 100).rounded()))%" } ?? "-"
    }
}

// One column per core, filled to its load.
private struct CPUCoreColumns: View {
    let usage: [Double]
    let cores: [core_s]
    let name: String

    var body: some View {
        let e = portalColor("\(self.name)_eCoresColor", .teal)
        let p = portalColor("\(self.name)_pCoresColor", .indigo)
        let s = portalColor("\(self.name)_sCoresColor", .orange)
        GeometryReader { geometry in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(self.usage.enumerated()), id: \.offset) { index, value in
                    let type = self.cores.first { $0.id == Int32(index) }?.type
                    let color = type == .efficiency ? e : type == .super ? s : p
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1.5).fill(.quaternary)
                        RoundedRectangle(cornerRadius: 1.5).fill(color)
                            .frame(height: geometry.size.height * min(max(value, 0), 1))
                    }
                }
            }
        }
    }
}
