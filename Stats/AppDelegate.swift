import Cocoa

import Kit
import UserNotifications

import CPU
import RAM
import Disk
import Net
import Battery
import Sensors
import GPU
import Bluetooth
import Clock
import Provable

var modules: [Module] = [
    CPU(),
    GPU(),
    RAM(),
    Disk(),
    Sensors(),
    Network(),
    Battery(),
    Bluetooth(),
    Clock(),
    Provable()
]

@main
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    internal var settingsWindow: SettingsWindow?
    internal var setupWindow: SetupWindow?
    
    internal var menuBarItem: NSStatusItem? = nil
    internal var combinedView: CombinedView = CombinedView()
    internal var modulesMounted: Bool = false
    
    
    internal var clickInNotification: Bool = false
    
    internal var pauseState: Bool {
        Store.shared.bool(key: "pause", defaultValue: false)
    }
    
    private var startTS: Date?
    private var launchStart: Date?
    private var terminateSource: DispatchSourceSignal?
    
    static func main() {
        // `macmon record ...`: a command-line recorder, no app (Stats/Recorder.swift).
        if CommandLine.arguments.dropFirst().first == "record" {
            exit(Recorder.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        // `macmon health`: whether the installed macmon is healthy, for provable (Stats/HealthCommand.swift).
        if CommandLine.arguments.dropFirst().first == "health" {
            exit(HealthCommand.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        // `macmon trace --root PID --out FILE`: provable's observer (Stats/TraceCommand.swift).
        // `provable check --observer PROGRAM` starts PROGRAM with `--root PID --out FILE` alone.
        if CommandLine.arguments.dropFirst().first == "trace" {
            exit(TraceCommand.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        if CommandLine.arguments.dropFirst().first == "--root" {
            exit(TraceCommand.run(Array(CommandLine.arguments.dropFirst())))
        }
        // `macmon keep-awake ...`: keep the Mac awake from the command line (Stats/KeepAwakeCommand.swift).
        if CommandLine.arguments.dropFirst().first == "keep-awake" {
            exit(KeepAwakeCommand.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        // At most one macmon that isn't a test copy (Stats/SingleInstance.swift).
        SingleInstance.claim()
        let launchStart = Date()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.launchStart = launchStart
        app.delegate = delegate
        app.run()
    }
    
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        let startingPoint = self.launchStart ?? Date()
        
        self.suppressStatusBarTilingConstraintUpdates()
        self.parseArguments()
        _ = KeepAwake.shared // puts back a brightness a crashed run left dimmed
        KeepAwake.shared.resumeAfterRelaunch() // the mode a SIGTERM (a deployment's relaunch) kept
        _ = KeepAwakeMenu.shared // shows the menu-bar cup while a keep-awake mode is on
        ScreenshotClipboard.shared.followSetting() // copies new screenshots to the clipboard when that's on
        LaunchAtLogin.dropLoginItemIfManaged()
        // SIGTERM (a deploy replacing the app, `launchctl bootout`, logout) quits like Quit does,
        // saving the database; the exit status is then 0, so a launch agent doesn't restart it.
        // Unlike Quit, it keeps a keep-awake mode for the next launch.
        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler { MainActor.assumeIsolated { KeepAwake.shared.stopForRelaunch(); NSApp.terminate(nil) } }
        terminate.resume()
        self.terminateSource = terminate
        self.ensureHelper()
        self.setup {
            modules.reversed().forEach{ $0.mount() }
            self.modulesMounted = true
            self.showSettingsIfNoActiveWidgets()
        }
        self.defaultValues()
        self.icon()
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForAppPause), name: .pause, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.handleToggleSettings), name: .toggleSettings, object: nil)
        
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handleKeyEvent(event)
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handleKeyEvent(event)
            return event
        }
        
        info("macmon started in \((startingPoint.timeIntervalSinceNow * -1).rounded(toPlaces: 4)) seconds")
        self.startTS = Date()
    }
    
    func applicationWillTerminate(_ aNotification: Notification) {
        modules.forEach{ $0.terminate() }
        KeepAwake.shared.stop()
        ScreenshotClipboard.shared.stop()
        DB.shared.flush()
    }
    
    func applicationDidUpdate(_ notification: Notification) {
        self.updateDockIcon()
    }
    
    internal func updateDockIcon() {
        let showDockIcon = Store.shared.bool(key: "dockIcon", defaultValue: false) && NSApp.windows.contains {
            $0.isMiniaturized || ($0.isVisible && $0.canBecomeMain)
        }
        let policy: NSApplication.ActivationPolicy = showDockIcon ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if self.clickInNotification {
            self.clickInNotification = false
            return true
        }
        guard let startTS = self.startTS, Date().timeIntervalSince(startTS) > 2 else { return false }
        
        let window = self.ensureSettingsWindow()
        if flag {
            window.makeKeyAndOrderFront(self)
        } else {
            window.setIsVisible(true)
        }
        
        return true
    }
    
    @objc private func handleToggleSettings(_ notification: Notification) {
        let module = notification.userInfo?["module"] as? String
        self.ensureSettingsWindow().open(module: module)
    }
    
    private func showSettingsIfNoActiveWidgets() {
        if self.pauseState { return }
        if Store.shared.bool(key: "CombinedModules", defaultValue: false), CombinedModulesWidget.current != .widgets { return }
        let hasActive = modules.contains(where: { $0.enabled != false && $0.available != false && $0.menuBar.widgets.contains(where: { $0.isActive }) })
        if hasActive { return }
        self.ensureSettingsWindow().setIsVisible(true)
    }
    
    internal func ensureSettingsWindow() -> SettingsWindow {
        if let w = self.settingsWindow { return w }
        let w = SettingsWindow()
        w.onClose = { [weak self] in self?.settingsWindow = nil }
        self.settingsWindow = w
        return w
    }
    
    internal func ensureSetupWindow() -> SetupWindow {
        if let w = self.setupWindow { return w }
        let w = SetupWindow()
        w.onClose = { [weak self] in self?.setupWindow = nil }
        self.setupWindow = w
        return w
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        self.clickInNotification = true
        completionHandler()
    }
}
