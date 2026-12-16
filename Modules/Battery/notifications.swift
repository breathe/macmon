import Cocoa
import SwiftUI
import Kit

class Notifications: NotificationsWrapper {
    private let lowID = "low"
    private let highID = "high"
    
    // Stored as a fraction ("0.2"), or "" for off.
    private var lowLevel: Double? { Double(Store.shared.string(key: "\(self.module)_notifications_low", defaultValue: "")) }
    private var highLevel: Double? { Double(Store.shared.string(key: "\(self.module)_notifications_high", defaultValue: "")) }
    
    public init(_ module: ModuleType) {
        super.init(module, [self.lowID, self.highID])
        self.setContent(SettingsSection {
            SettingsPicker("Low level notification", key: "\(self.module)_notifications_low", defaultValue: "", options: .list(notificationLevels))
            SettingsPicker("High level notification", key: "\(self.module)_notifications_high", defaultValue: "", options: .list(notificationLevels))
        })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func usageCallback(_ value: Battery_Usage) {
        if value.isCharging || !value.isBatteryPowered {
            self.hideNotification(self.lowID)
        }
        if let threshold = self.lowLevel, !value.isCharging {
            var subtitle = localizedString("Battery remaining", "\(Int(value.level * 100))")
            if value.timeToEmpty > 0 {
                subtitle += " (\(Double(value.timeToEmpty * 60).printSecondsToHoursMinutesSeconds()))"
            }
            self.checkDouble(id: self.lowID, value: value.level, threshold: threshold, title: localizedString("Low battery"), subtitle: subtitle, less: true)
        }
        
        if value.isBatteryPowered {
            self.hideNotification(self.highID)
        }
        if let threshold = self.highLevel, value.isCharging {
            var subtitle = localizedString("Battery remaining to full charge", "\(Int((1 - value.level) * 100))")
            if value.timeToCharge > 0 {
                subtitle += " (\(Double(value.timeToCharge * 60).printSecondsToHoursMinutesSeconds()))"
            }
            self.checkDouble(id: self.highID, value: value.level, threshold: threshold, title: localizedString("High battery"), subtitle: subtitle)
        }
    }
}
