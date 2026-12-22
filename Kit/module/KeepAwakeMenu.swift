import Cocoa

// The keep-awake menu (Kit/plugins/KeepAwake.swift does the work). It opens from the cup button
// in every popup's header and from the cup in the menu bar, which is there only while a mode is on.
public final class KeepAwakeMenu: NSObject, NSMenuDelegate {
    public static let shared = KeepAwakeMenu()

    private var statusItem: NSStatusItem?
    private let durations: [(String, TimeInterval?)] = [
        ("Until turned off", nil), ("1 hour", 3_600), ("2 hours", 7_200), ("4 hours", 14_400), ("8 hours", 28_800)
    ]

    override private init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(self.changed), name: KeepAwake.changed, object: nil)
        self.changed() // a mode put back at launch was announced before this observed it
    }

    // Full while the screen stays on, too; empty when off, and when only the Mac is kept running
    // (the popup's button tells those two apart by color, and the menu bar shows no cup when off).
    public static var symbol: String { KeepAwake.shared.mode.holdsScreen ? "cup.and.saucer.fill" : "cup.and.saucer" }

    // Whether the menu bar has the cup.
    public var isShown: Bool { self.statusItem != nil }

    public static var status: String {
        let keepAwake = KeepAwake.shared
        guard keepAwake.mode != .off else { return "Keep awake: off" }
        guard let until = keepAwake.until else { return "\(keepAwake.mode.title), until turned off" }
        return "\(keepAwake.mode.title), until \(until.formatted(date: .omitted, time: .shortened))"
    }

    public func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        self.fill(menu)
        return menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        self.fill(menu)
    }

    private func fill(_ menu: NSMenu) {
        let keepAwake = KeepAwake.shared
        let status = NSMenuItem(title: Self.status, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        for mode in KeepAwake.Mode.allCases where mode != .off && (mode != .dark || keepAwake.darkAvailable) {
            let item = NSMenuItem(title: mode.title, action: nil, keyEquivalent: "")
            item.state = keepAwake.mode == mode ? .on : .off
            let durations = NSMenu()
            for (index, (title, _)) in self.durations.enumerated() {
                let choice = NSMenuItem(title: title, action: #selector(self.choose(_:)), keyEquivalent: "")
                choice.target = self
                choice.representedObject = [mode.rawValue, index]
                durations.addItem(choice)
            }
            item.submenu = durations
            menu.addItem(item)
        }
        if keepAwake.mode != .off {
            let off = NSMenuItem(title: "Turn off", action: #selector(self.turnOff), keyEquivalent: "")
            off.target = self
            menu.addItem(off)
        }
        menu.addItem(.separator())
        let battery = NSMenuItem(title: "Stop below 20% battery", action: #selector(self.toggleBatteryFloor), keyEquivalent: "")
        battery.target = self
        battery.state = keepAwake.stopBelowBattery > 0 ? .on : .off
        menu.addItem(battery)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? [Any], let raw = choice.first as? String,
              let mode = KeepAwake.Mode(rawValue: raw), let index = choice.last as? Int else { return }
        KeepAwake.shared.set(mode, for: self.durations[index].1)
    }

    @objc private func turnOff() { KeepAwake.shared.set(.off) }

    @objc private func toggleBatteryFloor() {
        KeepAwake.shared.stopBelowBattery = KeepAwake.shared.stopBelowBattery > 0 ? 0 : 20
    }

    // The menu-bar cup: shown only while a mode is on, so it costs no space otherwise.
    @objc private func changed() {
        if KeepAwake.shared.mode == .off {
            if let item = self.statusItem { NSStatusBar.system.removeStatusItem(item) }
            self.statusItem = nil
            return
        }
        let item = self.statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = iconFromSymbol(name: Self.symbol, scale: .small)
        item.button?.toolTip = Self.status
        item.menu = self.makeMenu()
        self.statusItem = item
    }
}
