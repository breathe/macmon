import Cocoa
import SwiftUI
import Kit

public extension NSToolbarItem.Identifier {
    static let toggleButton = NSToolbarItem.Identifier("toggleButton")
    static let previewButton = NSToolbarItem.Identifier("previewButton")
}

class SettingsWindow: NSWindow, NSWindowDelegate, NSToolbarDelegate {
    private static let size: CGSize = CGSize(width: 720, height: 480)
    private static let frameAutosaveName = "net.breatheoften.macstats.Settings.WindowFrame"
    
    internal var onClose: (() -> Void)?
    
    private let mainView: MainView = MainView(frame: NSRect(x: 0, y: 0, width: 540, height: 480))
    private let sidebarView: SidebarView = SidebarView(frame: NSRect(x: 0, y: 0, width: 180, height: 480))
    
    private var dashboard: NSView = Dashboard()
    private var settings: ApplicationSettings = ApplicationSettings()
    
    private var toggleButton: NSControl? = nil
    private var activeModuleName: String? = nil
    private var visibleModuleName: String? = nil
    private var settingsPreviewButton: NSView? = nil
    
    init() {
        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: SettingsWindow.size.width,
                height: SettingsWindow.size.height
            ),
            styleMask: [.closable, .titled, .miniaturizable, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        
        let sidebarViewController = NSSplitViewController()
        
        let sidebarVC: NSViewController = NSViewController(nibName: nil, bundle: nil)
        sidebarVC.view = self.sidebarView
        let mainVC: NSViewController = NSViewController(nibName: nil, bundle: nil)
        mainVC.view = self.mainView
        
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        let contentItem = NSSplitViewItem(viewController: mainVC)
        
        sidebarItem.canCollapse = false
        contentItem.canCollapse = false
        
        sidebarViewController.addSplitViewItem(sidebarItem)
        sidebarViewController.addSplitViewItem(contentItem)
        
        contentItem.minimumThickness = 540
        
        let newToolbar = NSToolbar(identifier: "net.breatheoften.macstats.Settings.Toolbar")
        newToolbar.allowsUserCustomization = false
        newToolbar.autosavesConfiguration = true
        newToolbar.displayMode = .default
        newToolbar.delegate = self
        
        self.toolbar = newToolbar
        self.contentViewController = sidebarViewController
        self.titlebarAppearsTransparent = true
        if #unavailable(macOS 26.0) {
            self.backgroundColor = .clear
        }
        self.isRestorable = true
        self.isReleasedWhenClosed = false
        self.delegate = self
        self.minSize = NSSize(width: SettingsWindow.size.width, height: SettingsWindow.size.height-Constants.Popup.headerHeight)
        // UI tests neither restore nor save the window's frame (it lives in the user's own preferences).
        if !Store.uiTesting { self.setFrameAutosaveName(SettingsWindow.frameAutosaveName) }
        // A saved frame smaller than the minimum (e.g. from a squeezed layout) is not restored.
        if Store.uiTesting || !self.setFrameUsingName(SettingsWindow.frameAutosaveName) || self.frame.width < self.minSize.width || self.frame.height < self.minSize.height {
            self.setContentSize(SettingsWindow.size)
            self.positionCenter()
        }
        self.setIsVisible(false)
        
        let windowController = NSWindowController()
        windowController.window = self
        windowController.loadWindow()
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.menuCallback), name: .openModuleSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.externalModuleToggle), name: .toggleModule, object: nil)
        
        self.sidebarView.setModules(modules)
        self.sidebarView.openMenu("Dashboard")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: .openModuleSettings, object: nil)
        NotificationCenter.default.removeObserver(self, name: .toggleModule, object: nil)
    }
    
    func windowWillClose(_ notification: Notification) {
        self.updateReaderVisibility(visible: false)
        let onClose = self.onClose
        DispatchQueue.main.async {
            onClose?()
        }
    }
    
    override func setIsVisible(_ flag: Bool) {
        super.setIsVisible(flag)
        self.updateReaderVisibility(visible: flag && !self.isMiniaturized)
    }
    
    func windowDidMiniaturize(_ notification: Notification) {
        self.updateReaderVisibility(visible: false)
    }
    
    func windowDidDeminiaturize(_ notification: Notification) {
        self.updateReaderVisibility()
    }
    
    private func updateReaderVisibility(visible: Bool? = nil) {
        let name = (visible ?? (self.isVisible && !self.isMiniaturized)) ? self.activeModuleName : nil
        guard name != self.visibleModuleName else { return }
        self.visibleModuleName = name
        var info: [String: Any] = ["state": name != nil]
        if let name { info["module"] = name }
        NotificationCenter.default.post(name: .openWindow, object: self, userInfo: info)
    }
    
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == NSEvent.EventType.keyDown && event.modifierFlags.contains(.command) {
            if event.keyCode == 12 || event.keyCode == 13 {
                self.close()
                return true
            } else if event.keyCode == 46 {
                self.miniaturize(event)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    
    override func mouseUp(with: NSEvent) {
        NotificationCenter.default.post(name: .clickInSettings, object: nil, userInfo: nil)
    }
    
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .previewButton:
            let button = SettingsPreviewButton { [weak self] in
                guard let moduleName = self?.activeModuleName else { return }
                NotificationCenter.default.post(name: .togglePreview, object: nil, userInfo: ["module": moduleName])
            }
            self.settingsPreviewButton = button
            
            let toolbarItem = NSToolbarItem(itemIdentifier: itemIdentifier)
            toolbarItem.view = button
            toolbarItem.isBordered = false
            
            return toolbarItem
        case .toggleButton:
            let switchButton = NSSwitch()
            switchButton.state = .on
            switchButton.action = #selector(self.toggleEnable)
            switchButton.target = self
            switchButton.controlSize = .small
            self.toggleButton = switchButton
            
            let toolbarItem = NSToolbarItem(itemIdentifier: itemIdentifier)
            toolbarItem.toolTip = localizedString("Toggle the module")
            toolbarItem.view = switchButton
            toolbarItem.isBordered = false
            
            return toolbarItem
        default:
            return nil
        }
    }
    
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [.flexibleSpace, .previewButton, .toggleButton]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [.flexibleSpace, .previewButton, .toggleButton]
    }
    
    internal func open(module: String? = nil) {
        if !self.isVisible {
            self.setIsVisible(true)
        }
        NSApp.activate(ignoringOtherApps: true)
        self.makeKeyAndOrderFront(nil)
        
        if var name = module {
            if name == "Combined modules" { name = "Dashboard" }
            self.sidebarView.openMenu(name)
        }
        self.updateReaderVisibility()
    }
    
    @objc private func menuCallback(_ notification: Notification) {
        if let title = notification.userInfo?["module"] as? String {
            var view: NSView = NSView()
            if let detectedModule = modules.first(where: { $0.config.name == title }) {
                if let v = detectedModule.ensureSettingsWindow() {
                    view = v
                }
                self.activeModuleName = detectedModule.config.name
                toggleNSControlState(self.toggleButton, state: detectedModule.enabled ? .on : .off)
                self.toggleButton?.isHidden = false
                self.settingsPreviewButton?.isHidden = !detectedModule.config.hasPreview
            } else if title == "Dashboard" {
                self.activeModuleName = nil
                view = self.dashboard
                self.toggleButton?.isHidden = true
                self.settingsPreviewButton?.isHidden = true
            } else if title == "Settings" {
                self.activeModuleName = nil
                self.settings.viewWillAppear()
                view = self.settings
                self.toggleButton?.isHidden = true
                self.settingsPreviewButton?.isHidden = true
            }
            
            self.title = localizedString(title)
            
            self.mainView.setView(view)
            self.sidebarView.openMenu(title)
            self.updateReaderVisibility()
        }
    }
    
    @objc private func toggleEnable(_ sender: NSControl) {
        guard let moduleName = self.activeModuleName else { return }
        NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": moduleName, "state": controlState(sender)])
    }
    
    @objc private func externalModuleToggle(_ notification: Notification) {
        if let name = notification.userInfo?["module"] as? String, name == self.activeModuleName {
            if let state = notification.userInfo?["state"] as? Bool {
                toggleNSControlState(self.toggleButton, state: state ? .on : .off)
            }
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

// MARK: - MainView

private class MainView: NSView {
    fileprivate let container: NSStackView = NSStackView()
    
    private let background: NSVisualEffectView = {
        let view = NSVisualEffectView(frame: NSRect.zero)
        view.blendingMode = .withinWindow
        view.material = .contentBackground
        view.state = .active
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }()
    
    override init(frame: NSRect) {
        super.init(frame: NSRect.zero)
        
        self.translatesAutoresizingMaskIntoConstraints = false
        self.container.translatesAutoresizingMaskIntoConstraints = false
        
        self.addSubview(self.background, positioned: .below, relativeTo: .none)
        self.addSubview(self.container)
        
        NSLayoutConstraint.activate([
            self.background.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.background.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.background.topAnchor.constraint(equalTo: self.topAnchor),
            self.background.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            
            self.container.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            self.container.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.container.topAnchor.constraint(equalTo: self.topAnchor, constant: Constants.Popup.headerHeight*1.4),
            self.container.bottomAnchor.constraint(equalTo: self.bottomAnchor)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func setView(_ view: NSView) {
        self.container.subviews.forEach{ $0.removeFromSuperview() }
        self.container.addArrangedSubview(view)
        
        NSLayoutConstraint.activate([
            view.leftAnchor.constraint(equalTo: self.container.leftAnchor),
            view.rightAnchor.constraint(equalTo: self.container.rightAnchor),
            view.topAnchor.constraint(equalTo: self.container.topAnchor),
            view.bottomAnchor.constraint(equalTo: self.container.bottomAnchor)
        ])
    }
}

// MARK: - Sidebar

// The settings window's sidebar: Dashboard, the modules, and buttons for app settings, pause and quit.
@Observable
private final class SidebarModel {
    var selected: String? = nil
    var modules: [(name: String, icon: NSImage?)] = []
    var paused = Store.shared.bool(key: "pause", defaultValue: false)
}

private class SidebarView: NSView {
    private let model = SidebarModel()
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        self.widthAnchor.constraint(equalToConstant: frame.width).isActive = true
        let host = NSHostingView(rootView: SidebarContent(model: self.model))
        host.sizingOptions = [] // fills the sidebar; a list's ideal size must not limit the window
        host.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            host.topAnchor.constraint(equalTo: self.topAnchor),
            host.bottomAnchor.constraint(equalTo: self.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForPause), name: .pause, object: nil)
    }
    
    isolated deinit {
        NotificationCenter.default.removeObserver(self, name: .pause, object: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // Selects a page and opens it (the window shows it when it gets the notification).
    fileprivate func openMenu(_ title: String) {
        guard self.model.selected != title else { return }
        self.model.selected = title
        NotificationCenter.default.post(name: .openModuleSettings, object: nil, userInfo: ["module": title])
    }
    
    fileprivate func setModules(_ list: [Module]) {
        self.model.modules = list.filter(\.available).map { ($0.config.name, $0.config.icon) }
    }
    
    @objc func listenForPause() {
        self.model.paused = Store.shared.bool(key: "pause", defaultValue: false)
    }
}

private struct SidebarContent: View {
    @Bindable var model: SidebarModel
    
    var body: some View {
        VStack(spacing: 0) {
            // A click selects and opens the page; the window then calls openMenu, which is a no-op.
            List(selection: Binding(get: { self.model.selected }, set: { title in
                self.model.selected = title
                if let title { NotificationCenter.default.post(name: .openModuleSettings, object: nil, userInfo: ["module": title]) }
            })) {
                SidebarRow(title: "Dashboard", icon: Image(systemName: "circle.grid.3x3.fill"), help: "Open dashboard")
                    .tag("Dashboard")
                    .accessibilityIdentifier("sidebar_Dashboard")
                Section {
                    ForEach(self.model.modules, id: \.name) { module in
                        SidebarRow(title: module.name, icon: module.icon.map { Image(nsImage: $0) }, help: "Open \(module.name) settings")
                            .tag(module.name)
                            .accessibilityIdentifier("sidebar_\(module.name)")
                    }
                }
            }
            .listStyle(.sidebar)
            HStack(spacing: 0) {
                self.button("Settings", "gear") {
                    NotificationCenter.default.post(name: .openModuleSettings, object: nil, userInfo: ["module": "Settings"])
                }
                self.button(self.model.paused ? "Resume the Stats" : "Pause the Stats", self.model.paused ? "play.fill" : "pause.fill") {
                    let paused = !Store.shared.bool(key: "pause", defaultValue: false)
                    Store.shared.set(key: "pause", value: paused)
                    self.model.paused = paused
                    NotificationCenter.default.post(name: .pause, object: nil, userInfo: ["state": paused])
                }
                self.button("Close application", "power") { NSApp.terminate(nil) }
            }
            .frame(height: 45)
        }
    }
    
    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(localizedString(title))
    }
}

private struct SidebarRow: View {
    let title: String
    let icon: Image?
    let help: String
    
    var body: some View {
        SwiftUI.Label {
            Text(localizedString(self.title))
        } icon: {
            if let icon = self.icon { icon.resizable().scaledToFit().frame(width: 18, height: 18) }
        }
        .help(localizedString(self.help))
    }
}

private class SettingsPreviewButton: NSStackView {
    private var callback: () -> Void
    
    private var settingsIcon: NSImage { iconFromSymbol(name: "gear", scale: .large) }
    private var previewIcon: NSImage { iconFromSymbol(name: "command", scale: .large) }
    
    private var button: NSButton? = nil
    private var isSettingsEnabled: Bool = false
    
    fileprivate init(callback: @escaping () -> Void) {
        self.callback = callback
        
        super.init(frame: .zero)
        
        self.translatesAutoresizingMaskIntoConstraints = false
        self.edgeInsets = NSEdgeInsets(
            top: Constants.Settings.margin,
            left: Constants.Settings.margin,
            bottom: Constants.Settings.margin,
            right: Constants.Settings.margin
        )
        self.spacing = Constants.Settings.margin
        
        let button = NSButton()
        button.toolTip = localizedString("Open module settings")
        button.bezelStyle = .regularSquare
        button.translatesAutoresizingMaskIntoConstraints = false
        button.imageScaling = .scaleNone
        button.image = self.settingsIcon
        button.contentTintColor = .secondaryLabelColor
        button.isBordered = false
        button.action = #selector(self.action)
        button.target = self
        button.focusRingType = .none
        button.widthAnchor.constraint(equalToConstant: Constants.Widget.height).isActive = true
        self.button = button
        
        self.addArrangedSubview(button)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func action() {
        guard let button = self.button else { return }
        self.callback()
        
        self.isSettingsEnabled = !self.isSettingsEnabled
        
        if self.isSettingsEnabled {
            button.image = self.previewIcon
            button.toolTip = localizedString("Close module settings")
        } else {
            button.image = self.settingsIcon
            button.toolTip = localizedString("Open module settings")
        }
    }
}
