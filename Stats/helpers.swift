import Cocoa
import Kit
import UserNotifications

extension AppDelegate {
    internal func parseArguments() {
        let args = CommandLine.arguments
        
        if args.contains("--reset") {
            debug("Receive --reset argument. Resetting store (UserDefaults)...")
            Store.shared.reset()
        }
        
        // Opens the settings window on a page ("Dashboard", "Settings" or a module name), e.g. for UI tests.
        if let index = args.firstIndex(of: "--open-settings"), args.indices.contains(index + 1) {
            let page = args[index + 1]
            DispatchQueue.main.async { self.ensureSettingsWindow().open(module: page) }
        }
        
        // Opens a module's popup ("Combined": the combined one) and pins it, for measuring what an
        // open popup costs (Kit/provable/view_cost.sh). Only for a test copy (`--ui-testing`).
        if Store.uiTesting, let index = args.firstIndex(of: "--open-popup"), args.indices.contains(index + 1) {
            let name = args[index + 1]
            // After the widgets are in the menu bar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if name == "Combined" {
                    self.combinedView.openPinnedPopup()
                } else if let module = modules.first(where: { $0.config.name == name && $0.enabled }) {
                    module.openPinnedPopup()
                } else {
                    error("--open-popup: no enabled module \(name)")
                }
            }
        }

        if let disableIndex = args.firstIndex(of: "--disable") {
            if args.indices.contains(disableIndex+1) {
                let disableModules = args[disableIndex+1].split(separator: ",")
                
                disableModules.forEach { (moduleName: Substring) in
                    if let module = modules.first(where: { $0.config.name.lowercased() == moduleName.lowercased()}) {
                        module.unmount()
                    }
                }
            }
        }
    }
    
    internal func defaultValues() {
        self.updateDockIcon()
    }
    
    internal func setup(completion: @escaping () -> Void) {
        if Store.shared.exist(key: "setupProcess") || Store.shared.exist(key: "runAtLoginInitialized") {
            completion()
            return
        }
        
        debug("showing the setup window")
        
        let window = self.ensureSetupWindow()
        window.show()
        window.finishHandler = {
            debug("setup is finished, starting the app")
            completion()
        }
        Store.shared.set(key: "setupProcess", value: true)
    }
    
    // The app assumes its privileged helper is installed (process CPU, GPU memory, fan control).
    // First-run setup has its own helper page, so this only runs once setup is done.
    internal func ensureHelper() {
        guard Store.shared.exist(key: "setupProcess") || Store.shared.exist(key: "runAtLoginInitialized") else { return }
        SMCHelper.shared.ensureInstalled { state in
            guard state != .enabled else { return }
            self.showHelperAlert(state)
        }
    }
    
    private func showHelperAlert(_ state: SMCHelperInstallState) {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "macmon"
        let alert = NSAlert()
        alert.messageText = "\(name) needs its helper"
        if state == .requiresApproval {
            alert.informativeText = "Turn on \(name) in System Settings › General › Login Items & Extensions so its helper can run. The helper reads CPU time and GPU memory for every process (including system processes) and controls the fans."
            alert.addButton(withTitle: "Open Login Items")
        } else {
            alert.informativeText = "The helper could not be installed. Without it, process lists and fan control are unavailable."
            alert.addButton(withTitle: "Try Again")
        }
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if state == .requiresApproval {
            SMCHelper.shared.openLoginItems()
        } else {
            self.ensureHelper()
        }
    }
    
    @objc internal func listenForAppPause() {
        for m in modules {
            if self.pauseState && m.enabled {
                m.disable()
            } else if !self.pauseState && !m.enabled && Store.shared.bool(key: "\(m.config.name)_state", defaultValue: m.config.defaultState) {
                m.enable()
            }
        }
        self.icon()
    }
    
    internal func icon() {
        if self.pauseState {
            guard self.menuBarItem == nil else { return }
            
            self.menuBarItem = NSStatusBar.system.statusItem(withLength: AppIcon.size.width)
            DispatchQueue.main.async(execute: {
                self.menuBarItem?.autosaveName = "Stats"
            })
            self.menuBarItem?.button?.addSubview(AppIcon())
            
            self.menuBarItem?.button?.target = self
            self.menuBarItem?.button?.action = #selector(self.openSettings)
            self.menuBarItem?.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        } else {
            if let item = self.menuBarItem {
                NSStatusBar.system.removeStatusItem(item)
            }
            self.menuBarItem = nil
        }
    }
    
    @objc internal func openSettings() {
        NotificationCenter.default.post(name: .toggleSettings, object: nil, userInfo: ["module": "Dashboard"])
    }
    
    internal func handleKeyEvent(_ event: NSEvent) {
        var keyCodes: [UInt16] = []
        if event.modifierFlags.contains(.control) { keyCodes.append(59) }
        if event.modifierFlags.contains(.shift) { keyCodes.append(60) }
        if event.modifierFlags.contains(.command) { keyCodes.append(55) }
        if event.modifierFlags.contains(.option) { keyCodes.append(58) }
        keyCodes.append(event.keyCode)
        
        guard !keyCodes.isEmpty,
              let module = modules.first(where: { $0.enabled && $0.popupKeyboardShortcut == keyCodes }),
              let widget = module.menuBar.widgets.first(where: { $0.isActive }),
              let window = widget.item.window else { return }
        
        NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
            "module": module.name,
            "widget": widget.type,
            "origin": window.frame.origin,
            "center": window.frame.width/2
        ])
    }
    
    // Workaround for the WindowServer "Invalid window" log spam on macOS Tahoe (#3212, #2829).
    //
    // On Tahoe every layout pass on an NSStatusBarWindow schedules a tiling-constraints sync
    // (-[NSWindow(NSFullScreen) _refreshTilingConstraints:]) that calls
    // SLSPackagesSetWindowConstraints with the window number. A status bar window has no regular
    // server-side window on Tahoe (the low 32 bits of its windowNumber are zero), so WindowServer
    // rejects every call and logs "_CGXPackagesSetWindowConstraints: Invalid window" on each
    // widget update. The gate (-[NSWindow(NSFullScreen) _needsTilingConstraintUpdate]) returns
    // true whenever the app is inactive, which for a menu bar app is almost always.
    //
    // Overriding the gate on NSStatusBarWindow only (a status bar window can never be tiled)
    // stops the sync from ever being scheduled; all other windows keep the default behavior.
    internal func suppressStatusBarTilingConstraintUpdates() {
        let selector = NSSelectorFromString("_needsTilingConstraintUpdate")
        guard let cls = NSClassFromString("NSStatusBarWindow"),
              let method = class_getInstanceMethod(cls, selector) else { return }
        let block: @convention(block) (AnyObject) -> Bool = { _ in false }
        class_addMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
}
