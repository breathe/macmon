import Cocoa
import SwiftUI
import Kit

internal class Settings: SwiftUISettings {
    private let title: String
    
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
        AnyView(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 2,
                                  options: .list(ReaderUpdateIntervals)) { [weak self] in self?.setInterval($0) }
                SettingsIntPicker("Update interval for top processes", key: "\(self.title)_updateTopInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { [weak self] in self?.setTopInterval($0) }
            }
            SettingsSection {
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 8,
                                  options: .numbers(NumbersOfProcesses)) { [weak self] _ in self?.callbackWhenUpdateNumberOfProcesses() }
            }
            if widgets.contains(.barChart) {
                CPUBarChartOptions(title: self.title) { [weak self] in self?.callback() }
            }
        })
    }
}

// Bar chart options that depend on each other: per-core bars and cluster grouping exclude each
// other, and either one turns off the system/user split.
private struct CPUBarChartOptions: View {
    let title: String
    let onChange: () -> Void
    @State private var perCore: Bool
    @State private var clusters: Bool
    @State private var split: Bool
    
    init(title: String, onChange: @escaping () -> Void) {
        self.title = title
        self.onChange = onChange
        self._perCore = State(initialValue: Store.shared.bool(key: "\(title)_usagePerCore", defaultValue: false))
        self._clusters = State(initialValue: Store.shared.bool(key: "\(title)_clustersGroup", defaultValue: false))
        self._split = State(initialValue: Store.shared.bool(key: "\(title)_splitValue", defaultValue: false))
    }
    
    var body: some View {
        SettingsSection {
            self.toggle("Show usage per core", self.$perCore)
            self.toggle("Cluster grouping", self.$clusters)
            self.toggle("Split the value (System/User)", self.$split)
                .disabled(self.perCore || self.clusters)
        }
        .onChange(of: self.perCore) { _, on in
            if on { self.clusters = false; self.split = false }
            self.save()
        }
        .onChange(of: self.clusters) { _, on in
            if on { self.perCore = false; self.split = false }
            self.save()
        }
        .onChange(of: self.split) { _, _ in self.save() }
    }
    
    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        SettingsRow(title) {
            Toggle("", isOn: value).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }
    
    private func save() {
        Store.shared.set(key: "\(self.title)_usagePerCore", value: self.perCore)
        Store.shared.set(key: "\(self.title)_clustersGroup", value: self.clusters)
        Store.shared.set(key: "\(self.title)_splitValue", value: self.split)
        self.onChange()
    }
}
