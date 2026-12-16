//  settings.swift

import Cocoa
import SwiftUI

public protocol Settings_v: NSView {
    func load(widgets: [widget_t])
}

open class PreviewWrapper: NSStackView {
    public let module: ModuleType
    public var contentLoaded: Bool = false
    
    public init(type: ModuleType) {
        self.module = type
        super.init(frame: NSRect.zero)
        
        self.orientation = .vertical
        self.distribution = .gravityAreas
        self.translatesAutoresizingMaskIntoConstraints = false
        self.spacing = Constants.Settings.margin
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.windowVisibilityChanged), name: .openWindow, object: nil)
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        guard let window = self.window else {
            self.releaseContent()
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(self.windowWillClose), name: NSWindow.willCloseNotification, object: window)
        self.prepareForDisplay()
    }
    
    // build preview controls when attached or reopened
    public final func prepareForDisplay() {
        guard !self.contentLoaded else { return }
        self.contentLoaded = true
        self.loadContent()
    }
    
    // release preview controls while retaining the latest readings
    public final func releaseContent() {
        guard self.contentLoaded else { return }
        self.contentLoaded = false
        self.unloadContent()
    }
    
    open func loadContent() {}
    open func unloadContent() {}
    
    @objc private func windowVisibilityChanged(_ notification: Notification) {
        if notification.userInfo?["state"] as? Bool == true && notification.userInfo?["module"] as? String == self.module.stringValue {
            self.prepareForDisplay()
        } else {
            self.releaseContent()
        }
    }
    
    @objc private func windowWillClose() {
        self.releaseContent()
    }
}

// A module's page in the settings window: its widgets, then tabs for module, widget, popup and
// notification settings; or, when toggled, the module's live preview.
open class Window: NSStackView {
    private let model: ModulePageModel
    private let previewModel = ModulePreviewState()
    private let settingsView = NSStackView()
    private let content = ScrollableStackView()
    private var previewView: NSView?
    private var overlay: NSView?
    
    init(
        config: module_c,
        widgets: [SWidget],
        modulePreview: PreviewWrapper?,
        moduleSettings: Settings_v?,
        popupSettings: Popup_p?,
        notificationsSettings: NotificationsWrapper?
    ) {
        self.model = ModulePageModel(
            config: config, widgets: widgets, moduleSettings: moduleSettings,
            popupSettings: (config.settingsConfig["popup"] as? Bool ?? false) ? popupSettings : nil,
            notifications: (config.settingsConfig["notifications"] as? Bool ?? false) ? notificationsSettings : nil
        )
        super.init(frame: NSRect.zero)
        self.orientation = .vertical
        self.alignment = .leading
        self.distribution = .fill
        
        // Settings: the widget strip and tab picker (SwiftUI), then the selected tab's views (AppKit).
        self.settingsView.orientation = .vertical
        self.settingsView.alignment = .leading
        self.settingsView.spacing = Constants.Settings.margin
        self.settingsView.edgeInsets = NSEdgeInsets(top: 0, left: Constants.Settings.margin, bottom: Constants.Settings.margin, right: Constants.Settings.margin)
        let header = NSHostingView(rootView: ModulePageHeader(model: self.model))
        header.sizingOptions = [.intrinsicContentSize]
        self.settingsView.addArrangedSubview(header)
        self.settingsView.addArrangedSubview(self.content)
        self.content.stackView.spacing = Constants.Settings.margin
        header.widthAnchor.constraint(equalTo: self.settingsView.widthAnchor, constant: -Constants.Settings.margin * 2).isActive = true
        self.content.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        self.addArrangedSubview(self.settingsView)
        self.settingsView.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        
        self.model.changed = { [weak self] in self?.showTab() }
        self.showTab()
        
        if config.previewConfig["available"] as? Bool ?? false, let preview = modulePreview {
            let view = self.makePreview(preview, module: config.name)
            // Pages open on the preview; `--no-preview` (UI tests) opens them on their settings.
            let startOnPreview = !CommandLine.arguments.contains("--no-preview")
            self.settingsView.isHidden = startOnPreview
            view.isHidden = !startOnPreview
            self.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
            self.previewView = view
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForOneView), name: .toggleOneView, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForToggleView), name: .togglePreview, object: nil)
    }
    
    isolated deinit {
        NotificationCenter.default.removeObserver(self, name: .toggleOneView, object: nil)
        NotificationCenter.default.removeObserver(self, name: .togglePreview, object: nil)
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setState(_ newState: Bool) {
        self.previewModel.enabled = newState
        self.overlay?.isHidden = newState // so it never takes clicks meant for the preview
    }
    
    // Puts the selected tab's views in the scroll area.
    private func showTab() {
        let stack = self.content.stackView
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        var views: [NSView] = []
        switch self.model.tab {
        case .module:
            if let view = self.model.moduleSettings { views = [view] }
        case .widgets:
            views = self.widgetSettingsViews()
        case .popup:
            if let view = self.model.popupSettings?.settings() { views = [view] }
        case .notifications:
            if let view = self.model.notifications { views = [view] }
        }
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
    
    private func widgetSettingsViews() -> [NSView] {
        let active = self.model.ordered.filter { $0.isActive && $0.type != .label }
        guard !active.isEmpty else {
            return [hostedSettings(Text(localizedString("No available widgets to configure")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80))]
        }
        var views: [NSView] = []
        if self.model.ordered.filter(\.isActive).count > 1 {
            let name = self.model.config.name
            views.append(hostedSettings(SettingsSection {
                SettingsToggle("Merge widgets", key: "\(name)_oneView", defaultValue: false) {
                    NotificationCenter.default.post(name: .toggleOneView, object: nil, userInfo: ["module": name])
                }
                .disabled(Store.shared.bool(key: "OneView", defaultValue: false))
            }))
        }
        for widget in active {
            views.append(hostedSettings(HStack(spacing: 8) {
                WidgetImage(image: widget.image)
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Color.white))
                Text(widget.type.name()).font(.system(size: 13))
            }))
            views.append(widget.item.settings())
        }
        return views
    }
    
    private func makePreview(_ preview: PreviewWrapper, module: String) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let scroll = ScrollableStackView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.stackView.edgeInsets = NSEdgeInsets(top: 0, left: Constants.Settings.margin, bottom: Constants.Settings.margin, right: Constants.Settings.margin)
        scroll.stackView.addArrangedSubview(preview)
        let overlay = NSHostingView(rootView: ModulePreviewOverlay(state: self.previewModel) {
            NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": module, "state": true])
        })
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.sizingOptions = []
        overlay.isHidden = self.previewModel.enabled
        self.overlay = overlay
        container.addSubview(scroll)
        container.addSubview(overlay)
        for view in [scroll, overlay] {
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        return container
    }
    
    @objc private func listenForOneView(_ notification: Notification) {
        guard notification.userInfo?["module"] == nil, self.model.tab == .widgets else { return }
        self.showTab()
    }
    
    @objc private func listenForToggleView(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String, name == self.model.config.name, let preview = self.previewView else { return }
        preview.isHidden.toggle()
        self.settingsView.isHidden.toggle()
    }
}

@Observable
final class ModulePageModel {
    enum Tab: String, CaseIterable {
        case module = "Module"
        case widgets = "Widgets"
        case popup = "Popup"
        case notifications = "Notifications"
    }
    
    let config: module_c
    let widgets: [SWidget]
    let moduleSettings: Settings_v?
    let popupSettings: Popup_p?
    let notifications: NotificationsWrapper?
    var tab = Tab.module {
        didSet { if tab != oldValue { self.changed() } }
    }
    var revision = 0 // bumps when the active widgets change
    @ObservationIgnored var changed: () -> Void = {}
    
    init(config: module_c, widgets: [SWidget], moduleSettings: Settings_v?, popupSettings: Popup_p?, notifications: NotificationsWrapper?) {
        self.config = config
        self.widgets = widgets
        self.moduleSettings = moduleSettings
        self.popupSettings = popupSettings
        self.notifications = notifications
        self.reloadModuleSettings()
    }
    
    var tabs: [Tab] {
        Tab.allCases.filter { tab in
            switch tab {
            case .popup: return self.popupSettings != nil
            case .notifications: return self.notifications != nil
            default: return true
            }
        }
    }
    
    // Active widgets first (in their menu bar order), then the rest.
    var ordered: [SWidget] {
        _ = self.revision
        let active = self.widgets.filter(\.isActive).sorted { $0.position < $1.position }
        let inactive = self.widgets.filter { !$0.isActive }.sorted { $0.position < $1.position }
        return active + inactive
    }
    
    func toggle(_ widget: SWidget) {
        widget.toggle(!widget.isActive)
        self.renumber()
        self.reloadModuleSettings()
        self.changed()
    }
    
    func move(_ widget: SWidget, by offset: Int) {
        var active = self.ordered.filter(\.isActive)
        guard let index = active.firstIndex(where: { $0 === widget }), active.indices.contains(index + offset) else { return }
        active.swapAt(index, index + offset)
        for (position, item) in active.enumerated() { item.position = position }
        self.revision += 1
        NotificationCenter.default.post(name: .widgetRearrange, object: nil, userInfo: ["module": self.config.name])
        if self.tab == .widgets { self.changed() }
    }
    
    private func renumber() {
        for (position, item) in self.ordered.enumerated() { item.position = position }
        self.revision += 1
        NotificationCenter.default.post(name: .widgetRearrange, object: nil, userInfo: ["module": self.config.name])
    }
    
    // Some module options only apply to certain widgets.
    private func reloadModuleSettings() {
        self.moduleSettings?.load(widgets: self.widgets.filter(\.isActive).map(\.type))
    }
}

private struct ModulePageHeader: View {
    let model: ModulePageModel
    
    var body: some View {
        VStack(alignment: .leading, spacing: Constants.Settings.margin) {
            WidgetStrip(model: self.model)
            Picker("", selection: Binding(get: { self.model.tab }, set: { self.model.tab = $0 })) {
                ForEach(self.model.tabs, id: \.self) { Text(localizedString($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("moduleTabs")
        }
    }
}

// The module's widgets: click one to turn it on or off; right-click an active one to move it.
private struct WidgetStrip: View {
    let model: ModulePageModel
    
    var body: some View {
        let widgets = self.model.ordered
        let activeCount = widgets.filter(\.isActive).count
        HStack(spacing: Constants.Settings.margin) {
            ForEach(Array(widgets.enumerated()), id: \.element.type) { index, widget in
                if index == activeCount && activeCount > 0 {
                    Divider().frame(height: Constants.Widget.height)
                }
                Button { self.model.toggle(widget) } label: {
                    WidgetImage(image: widget.isActive || widget.image.isTemplate ? widget.image : grayscaleImage(widget.image) ?? widget.image)
                        .opacity(widget.isActive ? 1 : 0.75)
                        .padding(.horizontal, Constants.Widget.spacing)
                        .frame(height: Constants.Widget.height)
                        .background(RoundedRectangle(cornerRadius: 2).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.87)))
                }
                .buttonStyle(.plain)
                .help(widget.type.name())
                .accessibilityIdentifier("widget_\(widget.type.rawValue)")
                .accessibilityValue(widget.isActive ? "on" : "off")
                .contextMenu {
                    if widget.isActive {
                        Button(localizedString("Move left")) { self.model.move(widget, by: -1) }.disabled(index == 0)
                        Button(localizedString("Move right")) { self.model.move(widget, by: 1) }.disabled(index >= activeCount - 1)
                    }
                    Button(localizedString(widget.isActive ? "Remove from menu bar" : "Add to menu bar")) { self.model.toggle(widget) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Constants.Settings.margin)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
    }
}

// A widget's menu bar image on the white swatch; template images (the icon widget) draw in black.
private struct WidgetImage: View {
    let image: NSImage
    
    var body: some View {
        if self.image.isTemplate {
            Image(nsImage: self.image).renderingMode(.template).foregroundStyle(.black)
        } else {
            Image(nsImage: self.image)
        }
    }
}

@Observable
final class ModulePreviewState {
    var enabled = true
}

// Covers the module's preview, with an Enable button, while the module is off.
private struct ModulePreviewOverlay: View {
    let state: ModulePreviewState
    let enable: () -> Void
    
    var body: some View {
        if !self.state.enabled {
            ZStack {
                Rectangle().fill(.regularMaterial)
                VStack(spacing: Constants.Settings.margin) {
                    Text(localizedString("Preview is unavailable while module is disabled."))
                        .font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
                    Button(localizedString("Enable"), action: self.enable)
                }
                .padding(Constants.Settings.margin * 2)
                .background(RoundedRectangle(cornerRadius: Constants.Settings.margin).fill(Color(nsColor: .windowBackgroundColor)))
            }
        }
    }
}
