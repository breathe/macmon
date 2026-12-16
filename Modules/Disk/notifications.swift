import Cocoa
import SwiftUI
import Kit

class Notifications: NotificationsWrapper {
    private let utilizationID = "utilization"
    
    public init(_ module: ModuleType) {
        super.init(module, [self.utilizationID])
        self.setContent(SettingsSection { self.thresholdRow("Usage", self.utilizationID, defaultValue: 80) })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func utilizationCallback(_ value: Double) {
        guard let threshold = self.threshold(self.utilizationID, defaultValue: 80) else { return }
        self.checkDouble(id: self.utilizationID, value: value, threshold: threshold, title: localizedString("Disk utilization threshold"),
                         subtitle: localizedString("Disk utilization is", "\(Int(value * 100))%"))
    }
}
