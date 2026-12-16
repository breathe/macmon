import Cocoa
import SwiftUI
import Kit

@Observable
final class BluetoothNotificationsModel {
    var devices: [(id: String, name: String)] = []
}

// A low-battery threshold per device.
class Notifications: NotificationsWrapper {
    let model = BluetoothNotificationsModel()
    
    public init(_ module: ModuleType) {
        super.init(module)
        self.setContent(BluetoothNotificationsView(model: self.model))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func callback(_ list: [BLEDevice]) {
        let devices = list.map { (id: $0.id, name: $0.name) }
        if devices.map(\.id) != self.model.devices.map(\.id) || devices.map(\.name) != self.model.devices.map(\.name) {
            self.model.devices = devices
        }
        
        let title = localizedString("Bluetooth threshold")
        for device in list {
            guard let threshold = Double(device.notificationThreshold) else { continue }
            for level in device.batteryLevel {
                guard let value = Double(level.value) else { continue }
                self.checkDouble(id: device.id, value: value / 100, threshold: threshold, title: title,
                                 subtitle: "\(localizedString(device.name)): \(level.value)%", less: true)
            }
        }
    }
}

private struct BluetoothNotificationsView: View {
    let model: BluetoothNotificationsModel
    
    var body: some View {
        if self.model.devices.isEmpty {
            Text(localizedString("No Bluetooth devices are available"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            SettingsSection("Low battery") {
                ForEach(self.model.devices, id: \.id) { device in
                    SettingsPicker(device.name, key: "ble_\(device.id)_notification", defaultValue: "", options: .list(notificationLevels))
                }
            }
        }
    }
}
