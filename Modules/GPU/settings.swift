import Cocoa
import SwiftUI
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables.
<h3>Examples:</h3>
<ul>
<li>$usage - $fps</li>
<li>GPU: $usage ($temperature)</li>
<li>Render: $render, Tiler: $tiler</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$usage</b>: <small>GPU utilization.</small></li>
<li><b>$render</b>: <small>Renderer utilization.</small></li>
<li><b>$tiler</b>: <small>Tiler utilization.</small></li>
<li><b>$ane</b>: <small>Apple Neural Engine utilization.</small></li>
<li><b>$memory</b>: <small>GPU memory usage.</small></li>
<li><b>$fps</b>: <small>Frames per second.</small></li>
</ul>
"""

@Observable
final class GPUSettingsModel {
    var gpus: [String] = []
}

internal class Settings: SwiftUISettings {
    private let title: String
    private let model = GPUSettingsModel()
    
    public var selectedGPUHandler: (String) -> Void = {_ in }
    public var callback: (() -> Void) = {}
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setTopInterval: ((_ value: Int) -> Void) = {_ in }
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(GPUSettingsView(model: self.model, title: self.title, settings: self))
    }
    
    // Called on every reading; only a changed list of GPUs updates the view.
    internal func setList(_ gpus: GPUs) {
        let models = gpus.active().map(\.model)
        if models != self.model.gpus { self.model.gpus = models }
    }
    
    fileprivate func gpuSelected(_ key: String) { self.selectedGPUHandler(key) }
}

private struct GPUSettingsView: View {
    let model: GPUSettingsModel
    let title: String
    weak var settings: Settings?
    
    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setInterval($0) }
                SettingsIntPicker("Update interval for top processes", key: "\(self.title)_updateTopInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setTopInterval($0) }
            }
            SettingsSection {
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 8,
                                  options: .numbers(NumbersOfProcesses)) { _ in self.settings?.callbackWhenUpdateNumberOfProcesses() }
            }
            SettingsSection {
                SettingsPicker("GPU to show", key: "\(self.title)_gpu", defaultValue: "automatic",
                               options: [SettingsOption("automatic", "Automatic")] + self.model.gpus.map { SettingsOption($0, $0) }) {
                    self.settings?.gpuSelected(Store.shared.string(key: "\(self.title)_gpu", defaultValue: "automatic"))
                }
            }
        }
    }
}
