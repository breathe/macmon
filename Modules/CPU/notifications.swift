import Cocoa
import SwiftUI
import Kit

class Notifications: NotificationsWrapper {
    // Notification id, title, and how to get the value from a reading.
    private struct Check {
        let id: String
        let title: String
        let value: (CPU_Load) -> Double?
    }
    
    private let loads: [Check] = [
        Check(id: "totalLoad", title: "Total load", value: { $0.totalUsage }),
        Check(id: "systemLoad", title: "System load", value: { $0.systemLoad }),
        Check(id: "userLoad", title: "User load", value: { $0.userLoad })
    ]
    private let cores: [Check]
    
    public init(_ module: ModuleType) {
        let cpu = SystemKit.shared.device.info.cpu
        var cores: [Check] = []
        if (cpu?.eCores ?? 0) > 0 { cores.append(Check(id: "eCoresLoad", title: "Efficiency cores load", value: { $0.usageECores })) }
        if (cpu?.sCores ?? 0) > 0 { cores.append(Check(id: "sCoresLoad", title: "Super cores load", value: { $0.usageSCores })) }
        cores.append(Check(id: "pCoresLoad", title: "Performance cores load", value: { $0.usagePCores }))
        self.cores = cores
        super.init(module, (self.loads + cores).map(\.id))
        
        self.setContent(VStack(spacing: Constants.Settings.margin) {
            SettingsSection { ForEach(self.loads, id: \.id) { self.thresholdRow($0.title, $0.id) } }
            SettingsSection { ForEach(self.cores, id: \.id) { self.thresholdRow($0.title, $0.id) } }
        })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func loadCallback(_ value: CPU_Load) {
        for check in self.loads + self.cores {
            guard let threshold = self.threshold(check.id), let usage = check.value(value) else { continue }
            self.checkDouble(id: check.id, value: usage, threshold: threshold, title: localizedString("CPU usage threshold"),
                             subtitle: "\(localizedString(check.title)): \(Int(usage * 100))%")
        }
    }
}
