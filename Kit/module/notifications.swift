import Cocoa
import SwiftUI
import UserNotifications

open class NotificationsWrapper: NSStackView {
    public let module: String
    
    private var ids: [String: Bool?] = [:]
    private var streak: [String: Int] = [:]
    
    public init(_ module: ModuleType, _ ids: [String] = []) {
        self.module = module.stringValue
        super.init(frame: NSRect.zero)
        self.initIDs(ids)
        
        self.orientation = .vertical
        self.distribution = .gravityAreas
        self.translatesAutoresizingMaskIntoConstraints = false
        self.spacing = Constants.Settings.margin
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: Settings
    
    private var host: NSHostingView<AnyView>?
    
    // Shows the module's notification settings (SwiftUI) in the settings window.
    public func setContent<V: View>(_ view: V) {
        let root = AnyView(view.frame(maxWidth: .infinity, alignment: .leading))
        if let host = self.host {
            host.rootView = root
            return
        }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.intrinsicContentSize]
        self.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.host = host
    }
    
    // Store keys for a threshold named `name`: "<module>_notifications_<name>_state" and "..._value".
    public func stateKey(_ name: String) -> String { "\(self.module)_notifications_\(name)_state" }
    public func valueKey(_ name: String) -> String { "\(self.module)_notifications_\(name)_value" }
    
    // The threshold as a fraction when its switch is on, nil when off.
    public func threshold(_ name: String, defaultValue: Int = 75) -> Double? {
        guard Store.shared.bool(key: self.stateKey(name), defaultValue: false) else { return nil }
        return Double(Store.shared.int(key: self.valueKey(name), defaultValue: defaultValue)) / 100
    }
    
    // A percentage threshold row for `name`.
    public func thresholdRow(_ title: String, _ name: String, defaultValue: Int = 75) -> SettingsThreshold {
        SettingsThreshold(title, stateKey: self.stateKey(name), valueKey: self.valueKey(name), defaultValue: defaultValue)
    }
    
    public func willTerminate() {
        for id in self.ids {
            removeNotification(id.key)
        }
    }
    
    public func initIDs(_ ids: [String]) {
        for id in ids {
            let notificationID = "Stats_\(self.module)_\(id)"
            self.ids[notificationID] = nil
            self.streak[notificationID] = 0
            removeNotification(notificationID)
        }
    }
    
    public func checkDouble(id rid: String, value: Double, threshold: Double, title: String, subtitle: String, less: Bool = false, consecutive: Int = 2) {
        let id = "Stats_\(self.module)_\(rid)"
        let first = less ? value > threshold : value < threshold
        let second = less ? value <= threshold : value >= threshold
        
        if self.ids[id] != nil, first {
            removeNotification(id)
            self.ids[id] = nil
        }
        
        if first {
            self.streak[id] = 0
        }
        
        if self.ids[id] == nil && second {
            let count = (self.streak[id] ?? 0) + 1
            self.streak[id] = count
            if count >= max(1, consecutive) {
                self.showNotification(id: id, title: title, subtitle: subtitle)
                self.ids[id] = true
                self.streak[id] = 0
            }
        }
    }
    
    public func newNotification(id rid: String, title: String, subtitle: String? = nil) {
        let id = "Stats_\(self.module)_\(rid)"
        
        if self.ids[id] != nil {
            removeNotification(id)
            self.ids[id] = nil
        }
        
        self.showNotification(id: id, title: title, subtitle: subtitle)
        self.ids[id] = true
    }
    
    public func hideNotification(_ rid: String) {
        let id = "Stats_\(self.module)_\(rid)"
        if self.ids[id] != nil {
            removeNotification(id)
            self.ids[id] = nil
        }
    }
    
    private func showNotification(id: String, title: String, subtitle: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let value = subtitle {
            content.subtitle = value
        }
        content.sound = UNNotificationSound.default
        
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        center.add(request) { (error: Error?) in
            if let err = error {
                print(err)
            }
        }
    }
}
