import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so a sensor's
// history is ready when it is expanded.
@Observable
final class SensorsPopupModel {
    static let historyLength = 120

    var sensors: [Sensor_p] = []
    var histories: [String: [Double]] = [:]
    var expanded: Set<String> = []
    var fanValue: FanValue
    var showUnknown: Bool

    init(fanValue: FanValue, showUnknown: Bool) {
        self.fanValue = fanValue
        self.showUnknown = showUnknown
    }

    // A new set of sensors (at launch, or after HID/unknown sensors were toggled).
    func setSensors(_ sensors: [Sensor_p]) {
        let keys = Set(sensors.map(\.key))
        self.histories = self.histories.filter { keys.contains($0.key) }
        self.expanded = self.expanded.filter { keys.contains($0) }
        self.update(sensors)
    }

    func update(_ sensors: [Sensor_p]) {
        self.sensors = sensors
        for sensor in sensors where sensor is Sensor {
            var history = self.histories[sensor.key, default: []]
            history.append(sensor.value)
            if history.count > SensorsPopupModel.historyLength {
                history.removeFirst(history.count - SensorsPopupModel.historyLength)
            }
            self.histories[sensor.key] = history
        }
    }

    var visible: [Sensor_p] {
        self.sensors.filter { $0.popupState && (self.showUnknown || $0.group != .unknown) }
    }

    var fans: [Fan] {
        self.visible.compactMap { $0 as? Fan }
    }

    // Non-fan sensors grouped by type, in the order the types first appear.
    var sections: [(type: SensorType, sensors: [Sensor_p])] {
        var order: [SensorType] = []
        var byType: [SensorType: [Sensor_p]] = [:]
        for sensor in self.visible where sensor.type != .fan {
            if byType[sensor.type] == nil { order.append(sensor.type) }
            byType[sensor.type, default: []].append(sensor)
        }
        return order.map { ($0, byType[$0] ?? []) }
    }

    func history(_ key: String) -> HistoryBuffer {
        let values = self.histories[key] ?? []
        let peak = values.max() ?? 0
        var buffer = HistoryBuffer(capacity: SensorsPopupModel.historyLength)
        let start = Date().addingTimeInterval(-Double(values.count))
        for (index, value) in values.enumerated() {
            buffer.append([peak > 0 ? max(value, 0) / peak : 0], at: start.addingTimeInterval(Double(index)))
        }
        return buffer
    }

    // Changes in these change the popup's height.
    var layoutSignature: [AnyHashable] {
        [self.visible.map(\.key), self.expanded.sorted()]
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: SensorsPopupModel

    private static var fanValue: FanValue {
        FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue)) ?? .percentage
    }
    private static var showUnknown: Bool {
        Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
    }

    public init() {
        self.model = SensorsPopupModel(fanValue: Popup.fanValue, showUnknown: Popup.showUnknown)
        super.init(.sensors)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(SensorsPopupView(model: self.model, toggle: { [weak self] key in self?.toggleExpanded(key) }))
    }

    internal func setup(_ values: [Sensor_p]?) {
        guard let values else { return }
        self.changingLayout {
            self.model.showUnknown = Popup.showUnknown
            self.model.setSensors(values)
        }
    }

    internal func usageCallback(_ values: [Sensor_p]) {
        self.changingLayout { self.model.update(values) }
    }

    private func toggleExpanded(_ key: String) {
        self.changingLayout {
            if self.model.expanded.contains(key) {
                self.model.expanded.remove(key)
            } else {
                self.model.expanded.insert(key)
            }
        }
    }

    private func changingLayout(_ update: () -> Void) {
        let before = self.model.layoutSignature
        update()
        if before != self.model.layoutSignature { self.contentSizeChanged() }
    }

    // MARK: Settings

    override func makeSettings() -> AnyView {
        AnyView(SensorsPopupSettings(model: self.model) { [weak self] in
            guard let self else { return }
            self.changingLayout { self.model.update(self.model.sensors) }
        })
    }
}

// The fan value format, and which sensors the popup shows.
private struct SensorsPopupSettings: View {
    let model: SensorsPopupModel
    let visibilityChanged: () -> Void

    private var sensors: [Sensor_p] {
        self.model.sensors.filter { self.model.showUnknown || $0.group != .unknown }
    }

    private var types: [SensorType] {
        var seen: [SensorType] = []
        for sensor in self.sensors where !seen.contains(sensor.type) { seen.append(sensor.type) }
        return seen
    }

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsPicker("Fan value", key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue, options: .list(FanValues)) {
                    self.model.fanValue = FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: "")) ?? .percentage
                }
            }
            ForEach(self.types, id: \.self) { type in
                SettingsSection(type.rawValue) {
                    ForEach(self.sensors.filter { $0.type == type }, id: \.key) { sensor in
                        SettingsToggle(sensor.name, key: "sensor_\(sensor.key)_popup", defaultValue: true, onChange: self.visibilityChanged)
                    }
                }
            }
        }
    }
}

// MARK: - View

struct SensorsPopupView: View {
    let model: SensorsPopupModel
    var toggle: (String) -> Void = { _ in }

    var body: some View {
        PopupContainer {
            if !self.model.fans.isEmpty {
                PopupSection("Fans") {
                    VStack(spacing: 6) {
                        ForEach(self.model.fans, id: \.key) { fan in
                            FanRow(fan: fan, value: self.model.fanValue)
                        }
                    }
                }
            }

            ForEach(self.model.sections, id: \.type) { section in
                PopupSection(section.type.rawValue) {
                    VStack(spacing: 3) {
                        ForEach(section.sensors, id: \.key) { sensor in
                            SensorRow(sensor: sensor, expanded: self.model.expanded.contains(sensor.key),
                                      history: self.model.expanded.contains(sensor.key) ? self.model.history(sensor.key) : nil,
                                      peak: self.model.histories[sensor.key]?.max(),
                                      toggle: { self.toggle(sensor.key) })
                        }
                    }
                }
            }
        }
    }
}

private struct FanRow: View {
    let fan: Fan
    let value: FanValue

    private var fraction: Double {
        guard self.fan.maxSpeed > 1 else { return 0 }
        return min(max(self.fan.value / self.fan.maxSpeed, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(self.fan.name).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(self.value == .percentage && self.fan.maxSpeed > 1 ? "\(self.fan.percentage)%" : self.fan.formattedValue)
                    .monospacedDigit()
            }
            .font(.system(size: 11))
            if self.fan.maxSpeed > 1 {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(Color.accentColor).frame(width: geometry.size.width * self.fraction)
                    }
                }
                .frame(height: 5)
                Text(self.value == .percentage
                     ? "\(Int(self.fan.value)) RPM · range \(Int(self.fan.minSpeed))–\(Int(self.fan.maxSpeed))"
                     : "range \(Int(self.fan.minSpeed))–\(Int(self.fan.maxSpeed)) RPM")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SensorRow: View {
    let sensor: Sensor_p
    let expanded: Bool
    let history: HistoryBuffer?
    let peak: Double?
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: self.toggle) {
                HStack(spacing: 4) {
                    Image(systemName: self.expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 8)
                    Text(localizedString(self.sensor.name)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(self.sensor.formattedPopupValue).monospacedDigit()
                }
                .font(.system(size: 11))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let history = self.history {
                PopupHistoryChart(history, series: [HistorySeries(self.sensor.type.rawValue.lowercased(), color: .accentColor, filled: true)],
                                  note: self.peak.map { "max \(self.format($0))" }, percentAxis: false)
                    .padding(.leading, 12)
            }
        }
    }

    private func format(_ value: Double) -> String {
        var copy = self.sensor
        copy.value = value
        return copy.formattedPopupValue
    }
}
