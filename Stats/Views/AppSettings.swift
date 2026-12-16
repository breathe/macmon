import Cocoa
import SwiftUI
import Kit

// The app's own settings page (General, combined modules, settings file, helper, stress tests).
class ApplicationSettings: NSStackView {
    private let model = AppSettingsModel()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Constants.Settings.width, height: Constants.Settings.height))
        self.translatesAutoresizingMaskIntoConstraints = false

        let host = NSHostingView(rootView: ScrollView {
            AppSettingsView(model: self.model)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Constants.Settings.margin)
                .padding(.bottom, Constants.Settings.margin)
        })
        host.sizingOptions = [] // fills the page; a scroll view's ideal size must not limit the window
        self.orientation = .vertical
        self.alignment = .leading
        self.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true

        NotificationCenter.default.addObserver(self, selector: #selector(self.helperStateChanged), name: .helperState, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self, name: .helperState, object: nil)
    }

    // Login items can change in System Settings while the window is closed.
    internal func viewWillAppear() {
        self.model.launchAtLogin = LaunchAtLogin.isEnabled
    }

    @objc private func helperStateChanged(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        self.model.helperInstalled = state
    }
}

@Observable
final class AppSettingsModel {
    var launchAtLogin = LaunchAtLogin.isEnabled
    var helperInstalled = true
    var uninstalling = false
    var order: [(name: String, icon: NSImage?)] = AppSettingsModel.combinedOrder()

    let cpuEfficiencyTest = CPUStressTest(type: .efficiency)
    let cpuPerformanceTest = CPUStressTest(type: .performance)
    let cpuSuperTest = CPUStressTest(type: .super)
    let gpuTest = GPUStressTest()
    var running: Set<String> = []

    static func combinedOrder() -> [(name: String, icon: NSImage?)] {
        modules.filter(\.available).sorted { $0.combinedPosition < $1.combinedPosition }.map { ($0.name, $0.config.icon) }
    }

    // Moves a module in the combined menu bar item.
    func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard self.order.indices.contains(target) else { return }
        self.order.swapAt(index, target)
        for (position, entry) in self.order.enumerated() {
            modules.first { $0.name == entry.name }?.combinedPosition = position
        }
        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: ["id": self.order[target].name])
    }
}

private struct AppSettingsView: View {
    let model: AppSettingsModel

    @State private var combined = Store.shared.bool(key: "CombinedModules", defaultValue: false)
    @State private var combinedWidget = CombinedModulesWidget.current.rawValue
    @State private var alternateDetails = Store.shared.bool(key: "CombinedModules_alternateDetails", defaultValue: true)

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            AppHeader()

            SettingsSection {
                SettingsPicker("Temperature", key: "temperature_units", defaultValue: "system",
                               options: .list(TemperatureUnits.filter { $0.key != "separator" }))
                SettingsToggle("Show icon in dock", key: "dockIcon", defaultValue: false) {
                    NSApp.updateWindows()
                    if !Store.shared.bool(key: "dockIcon", defaultValue: false) {
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                }
                SettingsRow("Start at login") {
                    if let agent = LaunchAtLogin.agent {
                        Text("by launch agent \(agent)").foregroundStyle(.secondary).help("Your configuration starts macmon at login and restarts it if it crashes")
                    } else {
                    Toggle("", isOn: Binding(get: { self.model.launchAtLogin }, set: { value in
                        LaunchAtLogin.isEnabled = value
                        self.model.launchAtLogin = LaunchAtLogin.isEnabled
                        Store.shared.set(key: "runAtLoginInitialized", value: true)
                    })).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    }
                }
                SettingsToggle("Keep the menubar items position", key: "keep_menubar_positions", defaultValue: false)
                SettingsRow("macOS widgets") {
                    Toggle("", isOn: Binding(get: { WidgetUpdates.enabled }, set: { WidgetUpdates.enabled = $0 }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
            }

            ScreenshotsSection(clipboard: ScreenshotClipboard.shared)

            self.combinedModules

            SettingsSection("Settings") {
                SettingsRow("Export settings") { Button(localizedString("Save"), action: AppSettingsFile.export) }
                SettingsRow("Import settings") { Button(localizedString("Choose file"), action: AppSettingsFile.import) }
                SettingsRow("Reset settings") { Button(localizedString("Reset"), action: AppSettingsFile.reset) }
            }

            if self.model.helperInstalled {
                SettingsSection {
                    SettingsRow("Uninstall privileged helper") {
                        Button(localizedString(self.model.uninstalling ? "Uninstalling…" : "Uninstall")) {
                            self.model.uninstalling = true
                            SMCHelper.shared.uninstall { success in
                                self.model.uninstalling = false
                                if !success {
                                    showAlert(localizedString("Could not uninstall the privileged helper"), nil, .warning)
                                }
                            }
                        }
                        .disabled(self.model.uninstalling)
                    }
                }
            }

            self.stressTests
        }
    }

    @ViewBuilder private var combinedModules: some View {
        SettingsSection {
            SettingsRow("Combined modules") {
                Toggle("", isOn: self.$combined).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            if self.combined {
                SettingsRow("Menu bar") {
                    Picker("", selection: self.$combinedWidget) {
                        ForEach(SettingsOption.list(CombinedModulesWidget.all), id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                    }
                    .labelsHidden().fixedSize()
                }
                if self.combinedWidget != CombinedModulesWidget.icon.rawValue {
                    ForEach(Array(self.model.order.enumerated()), id: \.element.name) { index, module in
                        HStack(spacing: 8) {
                            if let icon = module.icon {
                                Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                            }
                            Text(localizedString(module.name))
                            Spacer()
                            Button { self.model.move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.plain).disabled(index == 0)
                            Button { self.model.move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.plain).disabled(index == self.model.order.count - 1)
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 24)
                        .frame(minHeight: 28)
                    }
                }
                if self.combinedWidget == CombinedModulesWidget.widgets.rawValue {
                    SettingsPicker("Spacing", key: "CombinedModules_spacing", defaultValue: "none", options: .list(CombinedModulesSpacings)) {
                        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
                    }
                    SettingsToggle("Separator", key: "CombinedModules_separator", defaultValue: false) {
                        NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
                    }
                    SettingsToggle("Combined details", key: "CombinedModules_popup", defaultValue: true) {
                        NotificationCenter.default.post(name: .combinedModulesPopup, object: nil, userInfo: nil)
                    }
                    SettingsRow("Alternate details on click") {
                        Toggle("", isOn: self.$alternateDetails).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    }
                    if self.alternateDetails {
                        SettingsRow("Keyboard shortcut") {
                            Text(localizedString("Hold Option or Shift, or both.")).font(.system(size: 11)).foregroundStyle(.secondary)
                            CombinedShortcutRecorder().fixedSize()
                        }
                    }
                }
            }
        }
        .onChange(of: self.combined) { _, value in
            Store.shared.set(key: "CombinedModules", value: value)
            NotificationCenter.default.post(name: .toggleOneView, object: nil, userInfo: nil)
        }
        .onChange(of: self.combinedWidget) { _, value in
            CombinedModulesWidget.current = CombinedModulesWidget(rawValue: value) ?? .widgets
            NotificationCenter.default.post(name: .moduleRearrange, object: nil, userInfo: nil)
        }
        .onChange(of: self.alternateDetails) { _, value in
            Store.shared.set(key: "CombinedModules_alternateDetails", value: value)
        }
    }

    @ViewBuilder private var stressTests: some View {
        let cpu = SystemKit.shared.device.info.cpu
        SettingsSection("Stress tests") {
            if (cpu?.eCores ?? 0) > 0 {
                self.stressRow("Efficiency cores", id: "e", running: { self.model.cpuEfficiencyTest.isRunning },
                               start: { self.model.cpuEfficiencyTest.start() }, stop: { self.model.cpuEfficiencyTest.stop() })
            }
            if (cpu?.pCores ?? 0) > 0 {
                self.stressRow("Performance cores", id: "p", running: { self.model.cpuPerformanceTest.isRunning },
                               start: { self.model.cpuPerformanceTest.start() }, stop: { self.model.cpuPerformanceTest.stop() })
            }
            if (cpu?.sCores ?? 0) > 0 {
                self.stressRow("Super cores", id: "s", running: { self.model.cpuSuperTest.isRunning },
                               start: { self.model.cpuSuperTest.start() }, stop: { self.model.cpuSuperTest.stop() })
            }
            if let gpu = self.model.gpuTest {
                self.stressRow("GPU", id: "gpu", running: { gpu.isRunning }, start: { gpu.start() }, stop: { gpu.stop() })
            }
        }
    }

    private func stressRow(_ title: String, id: String, running: @escaping () -> Bool, start: @escaping () -> Void, stop: @escaping () -> Void) -> some View {
        SettingsRow(title) {
            Button(localizedString(self.model.running.contains(id) ? "Stop" : "Run")) {
                if running() {
                    stop()
                    self.model.running.remove(id)
                } else {
                    start()
                    self.model.running.insert(id)
                }
            }
        }
    }
}

private struct AppHeader: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("macmon").font(.system(size: 20))
            Text("\(localizedString("Version")) \(self.version)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .help("\(localizedString("Build number")) \(self.build)")
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

// The combined item's modifier keys (Option, Shift or both).
private struct CombinedShortcutRecorder: NSViewRepresentable {
    func makeNSView(context: Context) -> KeyboardShartcutView {
        KeyboardShartcutView(
            callback: { Store.shared.set(key: "CombinedModules_modifierKeys", value: $0) },
            value: Store.shared.array(key: "CombinedModules_modifierKeys", defaultValue: [58]) as? [UInt16] ?? [58],
            modifierKeys: [58, 60]
        )
    }

    func updateNSView(_ view: KeyboardShartcutView, context: Context) {}
}

// Whether readings are shared with the macOS widgets (stored in the app group the widgets read).
private enum WidgetUpdates {
    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: "\(Bundle.main.object(forInfoDictionaryKey: "TeamId") as? String ?? "").net.breatheoften.macstats.widgets")
    }

    static var enabled: Bool {
        get { WidgetUpdates.defaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false }
        set { WidgetUpdates.defaults?.set(newValue, forKey: "systemWidgetsUpdates_state") }
    }
}

private enum AppSettingsFile {
    static func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "macmon.plist"
        panel.showsTagField = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            Store.shared.export(to: url)
        }
    }

    static func `import`() {
        let panel = NSOpenPanel()
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.modalPanelWindow)))
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            Store.shared.import(from: url)
        }
    }

    static func reset() {
        let alert = NSAlert()
        alert.messageText = localizedString("Reset settings")
        alert.informativeText = localizedString("Reset settings text")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localizedString("Yes"))
        alert.addButton(withTitle: localizedString("No"))
        if alert.runModal() == .alertFirstButtonReturn {
            Store.shared.reset()
            restartApp(NSApp as Any)
        }
    }
}

// Copying new screenshots to the clipboard: the setting, the folder it watches, whether macmon may
// read it, and the last copy.
private struct ScreenshotsSection: View {
    let clipboard: ScreenshotClipboard

    var body: some View {
        SettingsSection("Screenshots") {
            SettingsToggle("Copy new screenshots to the clipboard", key: ScreenshotClipboard.key, defaultValue: false) {
                self.clipboard.update()
            }
            if let folder = self.clipboard.folder {
                SettingsRow("Folder") {
                    Button((folder.path as NSString).abbreviatingWithTildeInPath) {
                        NSWorkspace.shared.open(folder)
                    }
                    .buttonStyle(.link)
                    .help("macOS's screenshot location (Screenshot > Options); macmon follows it")
                }
                if !self.clipboard.readable {
                    SettingsRow("Access") {
                        Text("macmon can't read this folder").foregroundStyle(.red)
                        Button("Open Privacy settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                SettingsRow("Last copied") {
                    if let copy = self.clipboard.lastCopy {
                        Text("\(copy.at.formatted(date: .omitted, time: .standard)), \(Int((copy.delay * 1000).rounded())) ms after it was saved")
                            .foregroundStyle(.secondary)
                            .help(copy.name)
                    } else {
                        Text("Nothing since macmon started").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
