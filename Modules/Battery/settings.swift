import Cocoa
import SwiftUI
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables. Values include their units where applicable.
<h3>Examples:</h3>
<ul>
<li>$battery.power</li>
<li>$battery.level - $battery.power ($time.remaining)</li>
<li>$battery.status - $battery.temperature</li>
<li>Adapter: $adapter.power / $adapter.rating</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$battery.level</b>: <small>Battery charge percentage.</small></li>
<li><b>$battery.power</b>: <small>Battery charging or discharging power in watts, shown as a positive value. This is not total system power while connected to an adapter.</small></li>
<li><b>$battery.current</b>: <small>Battery current in milliamps, including its sign.</small></li>
<li><b>$battery.voltage</b>: <small>Battery voltage in volts.</small></li>
<li><b>$battery.temperature</b>: <small>Battery temperature in the selected temperature unit.</small></li>
<li><b>$battery.health</b>: <small>Maximum capacity as a percentage of design capacity.</small></li>
<li><b>$battery.cycles</b>: <small>Battery charge cycle count.</small></li>
<li><b>$battery.source</b>: <small>Current power source.</small></li>
<li><b>$battery.state</b>: <small>Battery health condition, when reported by macOS.</small></li>
<li><b>$battery.status</b>: <small>On battery, charging, fully charged, on hold, or plugged in.</small></li>
<li><b>$capacity.current</b>: <small>Current battery capacity in milliamp-hours.</small></li>
<li><b>$capacity.max</b>: <small>Maximum battery capacity in milliamp-hours.</small></li>
<li><b>$capacity.designed</b>: <small>Design battery capacity in milliamp-hours.</small></li>
<li><b>$adapter.power</b>: <small>Measured adapter input power in watts, including battery charging.</small></li>
<li><b>$adapter.voltage</b>: <small>Adapter voltage in volts.</small></li>
<li><b>$adapter.current</b>: <small>Adapter current in milliamps, calculated from measured power and voltage.</small></li>
<li><b>$adapter.rating</b>: <small>Reported adapter power rating in watts, not measured consumption.</small></li>
<li><b>$charging.current</b>: <small>Charging current reported by the charger in milliamps.</small></li>
<li><b>$charging.voltage</b>: <small>Charging voltage reported by the charger in volts.</small></li>
<li><b>$time.remaining</b>: <small>Time to discharge or charge, depending on the power source. Shows fully charged or on hold when applicable.</small></li>
<li><b>$time.empty</b>: <small>Estimated time until the battery is empty.</small></li>
<li><b>$time.charge</b>: <small>Estimated time until the battery is fully charged.</small></li>
<li><b>$ups.name</b>: <small>Connected UPS name.</small></li>
<li><b>$ups.level</b>: <small>UPS charge percentage.</small></li>
<li><b>$ups.source</b>: <small>UPS power source.</small></li>
<li><b>$ups.status</b>: <small>UPS charging or power status.</small></li>
</ul>
Temperature, health condition, and UPS details show Unavailable when missing.
Power, current, and voltage readings depend on hardware support and may show zero when unavailable.
Time estimates show Calculating or Unknown when not available.
"""

internal class Settings: SwiftUISettings {
    public var callback: (() -> Void) = {}
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    
    private let title: String
    private let textWidgetHelpPanel: HelpHUD = HelpHUD(textWidgetHelp)
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 8,
                                  options: .numbers(NumbersOfProcesses)) { [weak self] _ in self?.callbackWhenUpdateNumberOfProcesses() }
            }
            if widgets.contains(where: { $0 == .battery || $0 == .text }) {
                SettingsSection {
                    SettingsPicker("Time format", key: "\(self.title)_timeFormat", defaultValue: "short",
                                   options: .list(ShortLong)) { [weak self] in self?.callback() }
                }
            }
            if widgets.contains(.text) {
                SettingsSection {
                    SettingsTextField("Text widget value", key: "\(self.title)_textWidgetValue", defaultValue: "$battery.power",
                                      placeholder: "This will be visible in the text widget",
                                      help: self.textWidgetHelpPanel) { [weak self] in self?.callback() }
                }
            }
        })
    }
}
