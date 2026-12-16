import Cocoa
import SwiftUI
import Kit

@Observable
final class BluetoothSettingsModel {
    var devices: [(id: String, name: String)] = []
}

// Which devices' batteries the menu bar widget shows.
internal class Settings: SwiftUISettings {
    public var callback: (() -> Void) = {}
    let model = BluetoothSettingsModel()
    
    public override init() {
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(BluetoothSettingsView(model: self.model, callback: { [weak self] in self?.callback() }))
    }
    
    internal func setList(_ list: [BLEDevice]) {
        let devices = list.map { (id: $0.id, name: $0.name) }
        if devices.map(\.id) != self.model.devices.map(\.id) || devices.map(\.name) != self.model.devices.map(\.name) {
            self.model.devices = devices
        }
    }
}

private struct BluetoothSettingsView: View {
    let model: BluetoothSettingsModel
    let callback: () -> Void
    
    var body: some View {
        if self.model.devices.isEmpty {
            Text(localizedString("No Bluetooth devices are available"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            SettingsSection("Show in the widget") {
                ForEach(self.model.devices, id: \.id) { device in
                    SettingsToggle(device.name, key: "ble_\(device.id)", defaultValue: false, onChange: self.callback)
                }
            }
        }
    }
}
