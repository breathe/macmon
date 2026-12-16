import Cocoa
import SwiftUI
import Kit

private let setupSize: CGSize = CGSize(width: 700, height: 440)

internal class SetupWindow: NSWindow, NSWindowDelegate {
    internal var finishHandler: () -> Void = {}
    internal var onClose: (() -> Void)?
    
    private let view = NSHostingView(rootView: SetupView())
    private let vc: NSViewController = NSViewController(nibName: nil, bundle: nil)
    
    init() {
        self.view.sizingOptions = []
        self.view.frame = NSRect(origin: .zero, size: setupSize)
        self.vc.view = self.view
        
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: self.view.frame.width, height: self.view.frame.height),
            styleMask: [.closable, .titled],
            backing: .buffered,
            defer: true
        )
        
        self.contentViewController = self.vc
        self.animationBehavior = .default
        self.titlebarAppearsTransparent = true
        self.isReleasedWhenClosed = false
        self.delegate = self
        self.title = localizedString("macmon Setup")
        
        self.positionCenter()
        self.setIsVisible(false)
        
        let windowController = NSWindowController()
        windowController.window = self
        windowController.loadWindow()
    }
    
    internal func show() {
        self.setIsVisible(true)
        NSApp.activate(ignoringOtherApps: true)
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
    }
    
    internal func hide() {
        self.close()
    }
    
    func windowWillClose(_ notification: Notification) {
        self.finishHandler()
        let onClose = self.onClose
        DispatchQueue.main.async {
            onClose?()
        }
    }
    
    private func positionCenter() {
        guard let screen = windowScreen else {
            self.center()
            return
        }
        self.setFrameOrigin(centeredOrigin(for: self.frame.size, on: screen))
    }
}

// MARK: - Pages

private enum SetupPage: Int, CaseIterable {
    case welcome, preset, startAtLogin, helper, end
}

private struct SetupView: View {
    @State private var page = SetupPage.welcome
    
    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch self.page {
                case .welcome: SetupWelcome()
                case .preset: SetupPresets()
                case .startAtLogin: SetupStartAtLogin()
                case .helper: SetupHelper()
                case .end: SetupEnd()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            Divider()
            HStack {
                Button(localizedString("Previous")) { self.go(-1) }
                    .disabled(self.page == .welcome)
                    .help(localizedString("Previous page"))
                    .accessibilityIdentifier("setup_previous")
                Button(localizedString(self.page == .end ? "Finish" : "Next")) {
                    if self.page == .end {
                        NSApp.windows.first { $0 is SetupWindow }.map { ($0 as? SetupWindow)?.hide() }
                    } else {
                        self.go(1)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("setup_next")
                .help(localizedString(self.page == .end ? "Finish setup" : "Next page"))
            }
            .controlSize(.large)
            .frame(height: 60)
        }
        .frame(width: setupSize.width, height: setupSize.height)
    }
    
    private func go(_ offset: Int) {
        self.page = SetupPage(rawValue: self.page.rawValue + offset) ?? self.page
    }
}

private struct SetupPageLayout<Content: View>: View {
    let title: String
    let message: String?
    let content: Content
    
    init(_ title: String, message: String? = nil, @ViewBuilder content: () -> Content = { SwiftUI.EmptyView() }) {
        self.title = title
        self.message = message
        self.content = content()
    }
    
    var body: some View {
        VStack(spacing: 16) {
            Text(self.title).font(.system(size: 20, weight: .semibold))
            if let message = self.message {
                Text(message).font(.system(size: 13)).multilineTextAlignment(.center).frame(maxWidth: 440)
            }
            self.content
        }
    }
}

private struct SetupWelcome: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 120, height: 120)
            SetupPageLayout("Welcome to macmon",
                            message: "A system monitor for your menu bar. It only reads what your Mac reports and never sends anything anywhere.")
        }
    }
}

private struct SetupPresets: View {
    private static let presets: [(name: String, items: [(module: ModuleType, widget: widget_t)])] = [
        ("Default", [(.CPU, .mini), (.RAM, .mini), (.disk, .mini), (.network, .speed), (.battery, .battery)]),
        ("Basic", [(.CPU, .mini), (.RAM, .mini)]),
        ("Recommended", [(.CPU, .mini), (.RAM, .barChart), (.disk, .barChart), (.network, .speed)]),
        ("Extended", [(.CPU, .lineChart), (.GPU, .mini), (.RAM, .barChart), (.disk, .barChart), (.sensors, .label), (.network, .speed), (.battery, .battery)])
    ]
    private static let allModules: [ModuleType] = [.CPU, .GPU, .RAM, .disk, .sensors, .network, .battery, .bluetooth, .clock]
    
    @State private var selected: Int? = nil
    
    var body: some View {
        SetupPageLayout(localizedString("Select preset"), message: localizedString("select_preset_message")) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(SetupPresets.presets.enumerated()), id: \.offset) { index, preset in
                    Button { self.select(index) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: self.selected == index ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(self.selected == index ? Color.accentColor : .secondary)
                            Text(localizedString(preset.name)).font(.system(size: 13, weight: .medium)).frame(width: 110, alignment: .leading)
                            HStack(spacing: Constants.Widget.spacing * 2) {
                                ForEach(Array(preset.items.enumerated()), id: \.offset) { _, item in
                                    if let image = SetupPresets.widgetImage(item.module, item.widget) {
                                        Image(nsImage: image)
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .frame(height: Constants.Widget.height + 10)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(self.selected == index ? Color.accentColor.opacity(0.15) : Color.gray.opacity(0.14)))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.accentColor, lineWidth: self.selected == index ? 1.5 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("preset_\(preset.name)")
                }
            }
        }
    }
    
    private static func widgetImage(_ module: ModuleType, _ type: widget_t) -> NSImage? {
        modules.first { $0.config.name == module.stringValue }?.menuBar.widgets.first { $0.type == type }?.image
    }
    
    // Turns each module on with the preset's widget, or off.
    private func select(_ index: Int) {
        self.selected = index
        var widgets: [ModuleType: widget_t] = [:]
        SetupPresets.presets[index].items.forEach { widgets[$0.module] = $0.widget }
        for module in SetupPresets.allModules {
            let name = module.stringValue
            if let widget = widgets[module] {
                Store.shared.set(key: "\(name)_state", value: true)
                Store.shared.set(key: "\(name)_widget", value: widget.rawValue)
            } else {
                Store.shared.set(key: "\(name)_state", value: false)
            }
        }
        let mounted = (NSApp.delegate as? AppDelegate)?.modulesMounted ?? false
        let names = SetupPresets.allModules.map { $0.stringValue }
        modules.forEach { module in
            let name = module.config.name
            guard let position = names.firstIndex(of: name) else { return }
            let widget = widgets[SetupPresets.allModules[position]]
            if !mounted {
                module.enabled = widget != nil && module.available
                return
            }
            if let widget {
                module.menuBar.widgets.forEach { $0.toggle($0.type == widget) }
            }
            NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": name, "state": widget != nil])
        }
    }
}

private struct SetupStartAtLogin: View {
    @State private var enabled = LaunchAtLogin.isEnabled
    
    var body: some View {
        SetupPageLayout(localizedString("Start at login")) {
            if let agent = LaunchAtLogin.agent {
                Text("Your configuration starts macmon at login (launch agent \(agent)).")
            } else {
            Picker("", selection: self.$enabled) {
                Text(localizedString("Start the application automatically when starting your Mac")).tag(true)
                Text(localizedString("Do not start the application automatically when starting your Mac")).tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            }
        }
        .onChange(of: self.enabled) { _, value in
            LaunchAtLogin.isEnabled = value
            Store.shared.set(key: "runAtLoginInitialized", value: true)
        }
    }
}

private struct SetupHelper: View {
    @State private var state: SMCHelperInstallState? =
        SMCHelper.shared.isInstalled ? .enabled : (SMCHelper.shared.requiresApproval ? .requiresApproval : nil)
    @State private var working = false
    
    private var buttonTitle: String {
        switch self.state {
        case .enabled: return "Installed"
        case .requiresApproval: return "Open Login Items"
        case .failed: return "Try again"
        case nil: return "Install helper"
        }
    }
    
    private var status: String {
        switch self.state {
        case .enabled: return "The helper is running."
        case .requiresApproval: return "Turn on macmon in System Settings › General › Login Items & Extensions."
        case .failed: return "The helper could not be installed."
        case nil: return ""
        }
    }
    
    var body: some View {
        SetupPageLayout("Helper", message: "A small helper runs in the background as root. It only reads: disk activity and energy for every process, and network use per process, including system processes. macOS will ask you to allow it in Login Items.") {
            Button(self.buttonTitle) {
                if self.state == .requiresApproval {
                    SMCHelper.shared.openLoginItems()
                    return
                }
                self.working = true
                SMCHelper.shared.ensureInstalled { state in
                    self.working = false
                    self.state = state
                }
            }
            .disabled(self.state == .enabled || self.working)
            Text(self.status).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

private struct SetupEnd: View {
    var body: some View {
        SetupPageLayout(localizedString("The configuration is completed"),
                        message: "Everything is set up. Change modules, widgets and notifications any time in Settings.")
    }
}
