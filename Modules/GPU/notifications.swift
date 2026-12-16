import Cocoa
import SwiftUI
import Kit

class Notifications: NotificationsWrapper {
    private let usageID = "usage"
    
    public init(_ module: ModuleType) {
        super.init(module, [self.usageID])
        self.setContent(SettingsSection { self.thresholdRow("Usage", self.usageID) })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func usageCallback(_ value: Double) {
        guard let threshold = self.threshold(self.usageID) else { return }
        self.checkDouble(id: self.usageID, value: value, threshold: threshold, title: localizedString("GPU usage threshold"),
                         subtitle: localizedString("GPU usage is", "\(Int(value * 100))%"))
    }
}
