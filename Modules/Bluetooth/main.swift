import Foundation
import Kit

// One battery of a device: "battery", or a part such as "case", "left", "right".
nonisolated public struct BLEBattery: Codable, Sendable, Equatable {
    public let key: String
    public let value: String // percentage
    public var charging: Bool? = nil
    
    public init(key: String, value: String, charging: Bool? = nil) {
        self.key = key
        self.value = value
        self.charging = charging
    }
}

nonisolated public struct BLEDevice: Codable, Sendable, Equatable {
    let address: String
    var name: String
    var uuid: UUID?
    
    var RSSI: Int? = nil
    var batteryLevel: [BLEBattery] = []
    
    var isConnected: Bool = false
    var isPaired: Bool = false
    
    var vendorId: Int? = nil
    var productId: Int? = nil
    
    var id: String {
        self.uuid?.uuidString ?? self.address
    }
    
    var state: Bool {
        Store.shared.bool(key: "ble_\(self.id)", defaultValue: false)
    }
    var notificationThreshold: String {
        Store.shared.string(key: "ble_\(self.id)_notification", defaultValue: "")
    }
}

public class Bluetooth: Module {
    private var devicesReader: DevicesReader?
    private let popupView: Popup = Popup()
    private let settingsView: Settings = Settings()
    private let notificationsView: Notifications
    
    public init() {
        self.notificationsView = Notifications(.bluetooth)
        
        super.init(
            moduleType: .bluetooth,
            popup: self.popupView,
            settings: self.settingsView,
            notifications: self.notificationsView
        )
        guard self.available else { return }
        
        self.devicesReader = DevicesReader { [weak self] value in
            self?.batteryCallback(value)
        }
        
        self.settingsView.callback = { [weak self] in
            let reader = self?.devicesReader
            DispatchQueue.global(qos: .background).async { reader?.read() }
        }
        
        self.setReaders([self.devicesReader])
    }
    
    private func batteryCallback(_ raw: [BLEDevice]?) {
        guard let value = raw, self.enabled else { return }
        
        let active = value.filter{ $0.isPaired || ($0.isConnected && !$0.batteryLevel.isEmpty) }
        self.popupView.batteryCallback(active)
        self.settingsView.setList(active)
        self.notificationsView.callback(active)
        
        var list: [Stack_t] = []
        active.forEach { (d: BLEDevice) in
            if d.state {
                d.batteryLevel.forEach { (p: BLEBattery) in
                    list.append(Stack_t(key: "\(d.address)-\(p.key)", value: "\(p.value)%", label: d.name))
                }
            }
        }
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as StackWidget: widget.setValues(list)
            default: break
            }
        }
    }
}
