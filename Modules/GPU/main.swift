import Cocoa
import Kit

public typealias GPU_type = String
public enum GPU_types: GPU_type {
    case unknown = ""
    
    case integrated = "i"
    case external = "e"
    case discrete = "d"
}

nonisolated public struct GPU_Info: Codable, Sendable {
    public let id: String
    public let type: GPU_type
    
    public let IOClass: String
    public var model: String
    public var cores: Int? = nil
    
    public var state: Bool = true
    
    // Utilization (0...1) from the accelerator's PerformanceStatistics.
    public var utilization: Double? = nil
    public var renderUtilization: Double? = nil
    public var tilerUtilization: Double? = nil
    
    // Unified memory used by the GPU, in bytes; the limit is iogpu.wired_limit_mb (0 = system default).
    public var memory: Double? = nil
    public var memoryAllocated: Double? = nil
    public var memoryLimit: Double? = nil
    
    public var fps: Double? = nil
    
    // Apple silicon power and clocks, from IOReport. Each is nil when the channel is unavailable.
    public var power: Double? = nil            // watts
    public var frequency: Double? = nil        // MHz, average while the GPU is powered on
    public var frequencyMax: Double? = nil     // MHz, highest P-state
    public var activeResidency: Double? = nil  // 0...1, share of time the GPU was powered on
    public var throttled: Double? = nil        // 0...1, share of time under thermal (CLTM) limits
    public var powerTarget: String? = nil      // power-management target, e.g. "80-89%" of max GPU power
    public var anePower: Double? = nil         // watts; nil when this Mac doesn't populate the ANE channel
    
    public var thermalState: Int? = nil        // ProcessInfo.ThermalState raw value
    
    init(id: String, type: GPU_type, IOClass: String, model: String, utilization: Double? = nil, render: Double? = nil, tiler: Double? = nil) {
        self.id = id
        self.type = type
        self.IOClass = IOClass
        self.model = model
        self.utilization = utilization
        self.renderUtilization = render
        self.tilerUtilization = tiler
    }
}

nonisolated public struct GPUs: Codable, Sendable {
    public var list: [GPU_Info] = []
    
    internal func active() -> [GPU_Info] {
        return self.list.filter{ $0.state && $0.utilization != nil }.sorted{ $0.utilization ?? 0 > $1.utilization ?? 0 }
    }
}

public class GPU: Module {
    private let popupView: Popup
    private let settingsView: Settings
    private let portalView: Portal
    private let notificationsView: Notifications
    private let previewView: Preview
    
    private var infoReader: InfoReader? = nil
    private var processReader: ProcessReader? = nil
    private var neuralReader: NeuralEngineReader? = nil
    
    private var selectedGPU: String = ""
    
    private var showType: Bool {
        Store.shared.bool(key: "\(self.config.name)_showType", defaultValue: false)
    }
    
    private var systemWidgetsUpdatesState: Bool {
        self.userDefaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false
    }
    
    private var textValue: String {
        Store.shared.string(key: "\(self.name)_textWidgetValue", defaultValue: "$usage - $fps")
    }
    
    public init() {
        self.popupView = Popup(.GPU)
        self.settingsView = Settings(.GPU)
        self.portalView = Portal(.GPU, height: 70)
        self.notificationsView = Notifications(.GPU)
        self.previewView = Preview(.GPU)
        
        super.init(
            moduleType: .GPU,
            popup: self.popupView,
            settings: self.settingsView,
            portal: self.portalView,
            notifications: self.notificationsView,
            preview: self.previewView,
        )
        guard self.available else { return }
        
        self.infoReader = InfoReader(.GPU) { [weak self] value in
            self?.infoCallback(value)
        }
        self.processReader = ProcessReader(.GPU) { [weak self] value in
            self?.popupView.processCallback(value)
            self?.previewView.processCallback(value)
        }
        self.neuralReader = NeuralEngineReader(.GPU) { [weak self] value in
            self?.popupView.neuralCallback(value)
        }
        self.selectedGPU = Store.shared.string(key: "\(self.config.name)_gpu", defaultValue: self.selectedGPU)
        
        self.settingsView.selectedGPUHandler = { [weak self] value in
            self?.selectedGPU = value
            self?.infoReader?.read()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.infoReader?.setInterval(value)
        }
        self.settingsView.callback = { [weak self] in
            self?.infoReader?.read()
        }
        self.settingsView.callbackWhenUpdateNumberOfProcesses = { [weak self] in
            guard let self else { return }
            self.popupView.numberOfProcessesUpdated()
            self.previewView.numberOfProcessesUpdated()
            let reader = self.processReader
            DispatchQueue.global(qos: .utility).async { reader?.read() }
        }
        self.settingsView.setTopInterval = { [weak self] value in
            self?.processReader?.setInterval(value)
        }
        
        self.setReaders([self.infoReader, self.processReader, self.neuralReader])
    }
    
    public override func viewsVisibilityChanged() {
        self.updateDetailDemand()
    }

    // Power, clocks and frame rate come from an IOReport sample that costs about a percent of a
    // core; take it only while something shows them (CLAUDE.md invariants 3 and 10).
    private func updateDetailDemand() {
        let textUsesDetails = self.menuBar.widgets.contains { $0.isActive && $0.item is TextWidget } &&
            ["$power", "$frequency", "$fps", "$ane"].contains { self.textValue.contains($0) }
        self.infoReader?.setDetailed(self.viewsVisible || textUsesDetails || self.systemWidgetsUpdatesState)
    }

    private func infoCallback(_ raw: GPUs?) {
        self.updateDetailDemand() // widgets and their text can change at any time
        guard let value = raw, !value.list.isEmpty, self.enabled else {
            self.summaryCallback(nil)
            return
        }
        
        self.settingsView.setList(value)
        
        let activeGPUs = value.active()
        guard let activeGPU = activeGPUs.first(where: { $0.state }) ?? activeGPUs.first else {
            self.summaryCallback(nil)
            return
        }
        let selectedGPU: GPU_Info = activeGPUs.first{ $0.model == self.selectedGPU } ?? activeGPU
        guard let utilization = selectedGPU.utilization else {
            self.summaryCallback(nil)
            return
        }
        self.summaryCallback(utilization)
        
        self.popupView.loadCallback(selectedGPU)
        self.portalView.callback(selectedGPU)
        self.notificationsView.usageCallback(utilization)
        self.previewView.loadCallback(selectedGPU)
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                widget.setValue(utilization)
                widget.setTitle(self.showType ? "\(selectedGPU.type)GPU" : nil)
            case let widget as LineChart: widget.setValue(utilization)
            case let widget as BarChart: widget.setValue([[ColorValue(utilization)]])
            case let widget as Tachometer:
                widget.setValue([
                    ColorValue(utilization, color: NSColor.systemBlue)
                ])
            case let widget as TextWidget:
                var text = "\(self.textValue)"
                let pairs = TextWidget.parseText(text)
                pairs.forEach { pair in
                    var replacement: String? = nil
                    
                    switch pair.key {
                    case "$usage": replacement = "\(Int(utilization*100))%"
                    case "$render": replacement = "\(Int((selectedGPU.renderUtilization ?? 0)*100))%"
                    case "$tiler": replacement = "\(Int((selectedGPU.tilerUtilization ?? 0)*100))%"
                    case "$ane": replacement = selectedGPU.anePower.map { String(format: "%.2f W", $0) } ?? "-"
                    case "$power": replacement = selectedGPU.power.map { String(format: "%.1f W", $0) } ?? "-"
                    case "$frequency": replacement = selectedGPU.frequency.map { "\(Int($0)) MHz" } ?? "-"
                    case "$memory": replacement = Units(bytes: Int64(selectedGPU.memory ?? 0)).getReadableMemory(style: .memory)
                    case "$fps": replacement = "\(Int((selectedGPU.fps ?? 0).rounded()))"
                    default: return
                    }
                    
                    if let replacement {
                        let key = pair.value.isEmpty ? pair.key : "\(pair.key).\(pair.value)"
                        text = text.replacingOccurrences(of: key, with: replacement)
                    }
                }
                widget.setValue(text)
            default: break
            }
        }
        
        if self.systemWidgetsUpdatesState {
            SystemWidgetUpdates.shared.update(selectedGPU, key: "GPU@InfoReader", kinds: [GPU_entry.kind, "UnitedWidget"], defaults: self.userDefaults)
        }
    }
}
