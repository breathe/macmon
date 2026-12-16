import Cocoa
import SwiftUI
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables.
<h3>Examples:</h3>
<ul>
<li>$mem.used/$mem.total ($pressure.value)</li>
<li>Pressure: $pressure.value</li>
<li>Pressure: $pressure.percentage</li>
<li>Free: $mem.free</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$mem.total</b>: <small>Total RAM memory.</small></li>
<li><b>$mem.used</b>: <small>Used RAM memory.</small></li>
<li><b>$mem.free</b>: <small>Free RAM memory.</small></li>
<li><b>$mem.active</b>: <small>Active RAM memory.</small></li>
<li><b>$mem.inactive</b>: <small>Inactive RAM memory.</small></li>
<li><b>$mem.wired</b>: <small>Wired RAM memory.</small></li>
<li><b>$mem.compressed</b>: <small>Compressed RAM memory.</small></li>
<li><b>$mem.app</b>: <small>Used RAM memory by applications.</small></li>
<li><b>$mem.cache</b>: <small>Cached RAM memory.</small></li>
<li><b>$mem.swapins</b>: <small>The number of memory pages loaded in from virtual memory to physical memory.</small></li>
<li><b>$mem.swapouts</b>: <small>The number of memory pages swapped out to physical memory from virtual memory.</small></li>
<li><b>$swap.total</b>: <small>Total swap memory.</small></li>
<li><b>$swap.used</b>: <small>Used swap memory.</small></li>
<li><b>$swap.free</b>: <small>Free swap memory.</small></li>
<li><b>$pressure.value</b>: <small>Pressure value (normal, warning, critical).</small></li>
<li><b>$pressure.level</b>: <small>Pressure level (1, 2, 4).</small></li>
<li><b>$pressure.percentage</b>: <small>Memory pressure percentage (0–100%, or - when unavailable).</small></li>
</ul>
"""

internal class Settings: SwiftUISettings {
    private let title: String
    
    public var callback: (() -> Void) = {}
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setTopInterval: ((_ value: Int) -> Void) = {_ in }
    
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
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { [weak self] in self?.setInterval($0) }
                SettingsIntPicker("Update interval for top processes", key: "\(self.title)_updateTopInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { [weak self] in self?.setTopInterval($0) }
            }
            SettingsSection {
                SettingsToggle("Combined processes", key: "\(self.title)_combinedProcesses", defaultValue: false) { [weak self] in self?.callback() }
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 8,
                                  options: .numbers(NumbersOfProcesses)) { [weak self] _ in self?.callbackWhenUpdateNumberOfProcesses() }
            }
            if widgets.contains(.barChart) {
                SettingsSection {
                    SettingsToggle("Split the value (App/Wired/Compressed)", key: "\(self.title)_splitValue", defaultValue: false) { [weak self] in self?.callback() }
                }
            }
            if widgets.contains(.text) {
                SettingsSection {
                    SettingsTextField("Text widget value", key: "\(self.title)_textWidgetValue", defaultValue: "$mem.used/$mem.total ($pressure.value)",
                                      placeholder: "This will be visible in the text widget", help: self.textWidgetHelpPanel) { [weak self] in self?.callback() }
                }
            }
        })
    }
}
