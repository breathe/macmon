import Cocoa
import SwiftUI
import Kit

@Observable
final class SensorsSettingsModel {
    struct Item: Equatable {
        let key: String
        let name: String
        let type: SensorType
    }
    var sensors: [Item] = []
}

internal class Settings: SwiftUISettings {
    private let title: String
    private let model = SensorsSettingsModel()
    
    public var callback: (() -> Void) = {}
    public var HIDcallback: (() -> Void) = {}
    public var unknownCallback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var selectedHandler: (String) -> Void = {_ in }
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(SensorsSettingsView(model: self.model, title: self.title, widgets: widgets, settings: self))
    }
    
    public func setList(_ list: [Sensor_p]?) {
        guard let list else { return }
        let unknown = Store.shared.bool(key: "\(self.title)_unknown", defaultValue: false)
        let items = list.filter { unknown || $0.group != .unknown }.map { SensorsSettingsModel.Item(key: $0.key, name: $0.name, type: $0.type) }
        if items != self.model.sensors { self.model.sensors = items }
    }
}

private struct SensorsSettingsView: View {
    let model: SensorsSettingsModel
    let title: String
    let widgets: [widget_t]
    weak var settings: Settings?
    
    // Types in the order they first appear.
    private var types: [SensorType] {
        var seen: [SensorType] = []
        for item in self.model.sensors where !seen.contains(item.type) { seen.append(item.type) }
        return seen
    }
    
    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 3,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setInterval($0) }
            }
            SettingsSection {
                SettingsPicker("Fan value", key: "\(self.title)_fanValue", defaultValue: FanValue.percentage.rawValue,
                               options: .list(FanValues)) { self.settings?.callback() }
            }
            SettingsSection {
                SettingsToggle("Show unknown sensors", key: "\(self.title)_unknown", defaultValue: false) { self.settings?.unknownCallback() }
                SettingsToggle("HID sensors", key: "\(self.title)_hid", defaultValue: SystemKit.shared.device.platform == .m1) { self.settings?.HIDcallback() }
                if self.widgets.contains(.mini) {
                    SettingsPicker("Sensor to show", key: "\(self.title)_sensor", defaultValue: "Average System Total",
                                   options: self.model.sensors.map { SettingsOption($0.key, "\(localizedString($0.type.rawValue)) - \(localizedString($0.name))") }) {
                        self.settings?.selectedHandler(Store.shared.string(key: "\(self.title)_sensor", defaultValue: "Average System Total"))
                    }
                    .id(self.model.sensors.map(\.key))
                }
            }
            ForEach(self.types, id: \.self) { type in
                SettingsSection(type.rawValue) {
                    ForEach(self.model.sensors.filter { $0.type == type }, id: \.key) { item in
                        SettingsToggle(item.name, key: "sensor_\(item.key)", defaultValue: false) { self.settings?.callback() }
                    }
                }
            }
        }
    }
}
