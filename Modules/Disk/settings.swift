import Cocoa
import SwiftUI
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables.
<h3>Examples:</h3>
<ul>
<li>$capacity.free/$capacity.total</li>
<li>Free: $capacity.free ($percentage.used)</li>
<li>Used: $capacity.used ($percentage.used)</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$capacity.free</b>: <small>Free space of active drive.</small></li>
<li><b>$capacity.used</b>: <small>Used space of active drive.</small></li>
<li><b>$capacity.total</b>: <small>Total space of active drive.</small></li>
<li><b>$percentage.free</b>: <small>Free space (percentage) of active drive.</small></li>
<li><b>$percentage.used</b>: <small>Used space (percentage) of active drive.</small></li>
</ul>
"""

@Observable
final class DiskSettingsModel {
    var disks: [String] = []
}

internal class Settings: SwiftUISettings {
    private let title: String
    private let model = DiskSettingsModel()
    private let textWidgetHelpPanel: HelpHUD = HelpHUD(textWidgetHelp)
    
    public var selectedDiskHandler: (String) -> Void = {_ in }
    public var callback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setSMARTInterval: ((_ value: Int) -> Void) = {_ in }
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(DiskSettingsView(model: self.model, title: self.title, widgets: widgets, help: self.textWidgetHelpPanel, settings: self))
    }
    
    internal func setList(_ list: Disks) {
        let disks = list.map { $0.mediaName }
        if disks != self.model.disks { self.model.disks = disks }
    }
    
    // The network chart widget needs 1 s samples.
    public func setUpdateInterval(value: Int) {
        Store.shared.set(key: "\(self.title)_updateInterval", value: value)
        self.setInterval(value)
    }
}

private struct DiskSettingsView: View {
    let model: DiskSettingsModel
    let title: String
    let widgets: [widget_t]
    let help: HelpHUD
    weak var settings: Settings?
    
    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 10,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setInterval($0) }
            }
            SettingsSection {
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 5,
                                  options: .numbers(NumbersOfProcesses)) { _ in self.settings?.callbackWhenUpdateNumberOfProcesses() }
            }
            SettingsSection {
                SettingsPicker("Disk to show", key: "\(self.title)_disk", defaultValue: self.model.disks.first ?? "",
                               options: self.model.disks.map { SettingsOption($0, $0) }) {
                    self.settings?.selectedDiskHandler(Store.shared.string(key: "\(self.title)_disk", defaultValue: ""))
                }
                .id(self.model.disks)
                SettingsToggle("Show removable disks", key: "\(self.title)_removable", defaultValue: false) { self.settings?.callback() }
            }
            if self.widgets.contains(.speed) {
                SettingsSection {
                    SettingsPicker("Base", key: "\(self.title)_base", defaultValue: "byte", options: .list(SpeedBase))
                    SettingsPicker("Units", key: "\(self.title)_speedUnit", defaultValue: NetworkSpeedUnitAuto, options: .list(NetworkSpeedUnits))
                }
            }
            SettingsSection("SMART") {
                SettingsToggle("SMART", key: "\(self.title)_SMART", defaultValue: true) { self.settings?.callback() }
                SettingsIntPicker("Update interval", key: "\(self.title)_updateSMARTInterval", defaultValue: 30,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setSMARTInterval($0) }
                SettingsToggle("ATA SMART", key: "\(self.title)_ATASMART", defaultValue: false) { self.settings?.callback() }
            }
            if self.widgets.contains(.text) {
                SettingsSection {
                    SettingsTextField("Text widget value", key: "\(self.title)_textWidgetValue", defaultValue: "$capacity.free/$capacity.total",
                                      placeholder: "This will be visible in the text widget", help: self.help)
                }
            }
        }
    }
}
