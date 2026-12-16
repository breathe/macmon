import Cocoa
import SwiftUI
import Kit

@Observable
final class SensorsNotificationsModel {
    struct Item: Equatable {
        let key: String
        let name: String
        let type: SensorType
    }
    var sensors: [Item] = []
}

// A threshold per temperature sensor and fan.
class Notifications: NotificationsWrapper {
    private let model = SensorsNotificationsModel()
    
    private static let temperatureLevels: [SettingsOption] = [SettingsOption("", "Disabled")] +
        ["30", "35", "40", "45", "50", "55", "60", "65", "70", "75", "80", "85", "90", "96", "100", "105", "110"].compactMap { value in
            Double(value).map { SettingsOption(value, temperature($0)) }
        }
    
    public init(_ module: ModuleType) {
        super.init(module)
        self.setContent(SensorsNotificationsView(model: self.model))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func setup(_ values: [Sensor_p]? = nil) {
        guard let values else { return }
        let unknown = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
        let items = values.filter { ($0.type == .fan || $0.type == .temperature) && (unknown || $0.group != .unknown) }
            .map { SensorsNotificationsModel.Item(key: $0.key, name: $0.name, type: $0.type) }
        self.initIDs(items.map(\.key))
        if items != self.model.sensors { self.model.sensors = items }
    }
    
    internal func usageCallback(_ values: [Sensor_p]) {
        let title = localizedString("Sensor threshold")
        for sensor in values where !sensor.notificationThreshold.isEmpty {
            guard let threshold = Double(sensor.notificationThreshold) else { continue }
            self.checkDouble(id: sensor.key, value: sensor.value, threshold: threshold, title: title,
                             subtitle: "\(localizedString(sensor.name)): \(sensor.formattedPopupValue)")
        }
    }
    
    fileprivate static func options(for type: SensorType) -> [SettingsOption] {
        type == .temperature ? Notifications.temperatureLevels : .list(notificationLevels)
    }
}

private struct SensorsNotificationsView: View {
    let model: SensorsNotificationsModel
    
    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            ForEach([SensorType.temperature, .fan], id: \.self) { type in
                let sensors = self.model.sensors.filter { $0.type == type }
                if !sensors.isEmpty {
                    SettingsSection(type.rawValue) {
                        ForEach(sensors, id: \.key) { sensor in
                            SettingsPicker(sensor.name, key: "sensor_\(sensor.key)_notification", defaultValue: "", options: Notifications.options(for: type))
                        }
                    }
                }
            }
        }
    }
}
