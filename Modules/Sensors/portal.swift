import AppKit
import SwiftUI
import Kit

@Observable
final class SensorsPortalModel {
    var sensors: [Sensor_p] = []
    var keys: [String] = []

    // The sensors the popup shows (same choice), in reader order.
    func setup(_ values: [Sensor_p]) {
        let unknown = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
        self.keys = values.filter { $0.popupState && (unknown || $0.group != .unknown) }.map(\.key)
        self.update(values)
    }

    func update(_ values: [Sensor_p]) {
        let byKey = Dictionary(values.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        self.sensors = self.keys.compactMap { byKey[$0] }
    }
}

// Dashboard tile: a scrolling list of the sensors the popup shows.
public class Portal: SwiftUIPortal {
    private let model = SensorsPortalModel()

    public override func makeView() -> AnyView {
        AnyView(SensorsPortalView(model: self.model))
    }

    public func setup(_ values: [Sensor_p]? = nil) {
        guard let values else { return }
        self.model.setup(values)
    }

    public func usageCallback(_ values: [Sensor_p]) {
        guard self.window?.isVisible ?? false else { return }
        self.model.update(values)
    }
}

struct SensorsPortalView: View {
    let model: SensorsPortalModel

    private var fanValue: FanValue {
        FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue)) ?? .percentage
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(self.model.sensors, id: \.key) { sensor in
                    PopupDetailRow(localizedString(sensor.name), self.value(sensor))
                        .help(sensor.key)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func value(_ sensor: Sensor_p) -> String {
        if let fan = sensor as? Fan, self.fanValue == .percentage {
            return "\(fan.percentage)%"
        }
        return sensor.formattedPopupValue
    }
}
