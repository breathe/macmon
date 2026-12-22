import Foundation
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// fork: keep-awake, the one exception to "observe, never control" (CLAUDE.md invariant 9), and the
// only file allowed to ask macOS for anything (the provable check `invariants` enforces it).
//
// It only holds requests that macOS drops the moment this process exits:
// - `system`: no idle system sleep (the display still sleeps and locks as usual).
// - `screen`: no idle display sleep, so the lock never starts from idling. Nothing more: telling
//   macOS "the user is active" would also hold off a screen saver, but it keeps the whole Mac in
//   its active state (measurably more work for every app), so a screen saver, if one is set,
//   still starts and can lock.
// - `dark`: `screen`, with the built-in display's brightness at zero after 30 s without input
//   (backlight off, windows still drawn, session unlocked); the brightness keys light it until the
//   next 30 s of quiet, and turning the mode off restores it.
// Never anything stronger: closing the lid, choosing Sleep and macOS's low-battery and thermal
// sleeps all still happen, and no system setting is changed.
//
// Quit turns the mode off for good. A stop by SIGTERM (provable's deployment replacing the app,
// `launchctl bootout`) is a relaunch: the app keeps the mode and its end time, and the next launch
// within 10 minutes puts it back (`stopForRelaunch`, `resumeAfterRelaunch`). The deployment holds
// the Mac awake across the gap (nixos-home's `macmon-may-stop`).
public final class KeepAwake {
    public enum Mode: String, CaseIterable, Sendable {
        case off, screen, system, dark // the menu's order: the one people usually mean first

        public var title: String {
            switch self {
            case .off: return "Off"
            case .system: return "Keep the Mac running, screen can turn off"
            case .screen: return "Keep the screen on and unlocked"
            case .dark: return "Keep unlocked, screen dark"
            }
        }

        // Whether the display stays on (or unlocked behind a dark panel) rather than sleeping and locking.
        public var holdsScreen: Bool { self == .screen || self == .dark }
    }

    public static let shared = KeepAwake()
    public static let changed = Notification.Name("KeepAwakeChanged")

    public private(set) var mode: Mode = .off
    public private(set) var until: Date?
    // Stop when the battery runs below this percent while on battery (0: never).
    public var stopBelowBattery: Int {
        get { Store.shared.int(key: "KeepAwake_stopBelowBattery", defaultValue: 0) }
        set { Store.shared.set(key: "KeepAwake_stopBelowBattery", value: newValue) }
    }
    public var darkAvailable: Bool { Brightness.builtIn != nil }

    private var assertion: IOPMAssertionID = 0
    private var repeater: Repeater?
    private var end: DispatchWorkItem?
    // Brightness before dimming, in ten-thousandths, kept in the Store so a crash can't leave
    // the screen dark across a relaunch.
    private static let savedBrightnessKey = "KeepAwake_savedBrightness"

    // The mode a relaunch puts back: written by `stopForRelaunch`, read once at the next launch.
    struct Resume: Codable {
        var mode: String
        var stopped: TimeInterval   // seconds since 1970
        var until: TimeInterval?    // seconds since 1970; nil: until turned off
    }
    private static let resumeKey = "KeepAwake_resume"
    public static let resumeWithin: TimeInterval = 600

    private init() {
        // A previous run that died while dimmed: put the brightness back.
        if Store.shared.exist(key: Self.savedBrightnessKey) { self.undim() }
    }

    // Turns a mode on (for `duration`, or until turned off) or off.
    public func set(_ mode: Mode, for duration: TimeInterval? = nil) {
        if mode == .dark && !self.darkAvailable { return self.set(.screen, for: duration) }
        self.releaseAll()
        self.mode = mode
        self.until = duration.map { Date().addingTimeInterval($0) }
        if mode != .off {
            if !self.request() {
                error("keep-awake: macOS refused the \(mode.rawValue) request")
                self.mode = .off
                self.until = nil
            } else {
                self.tick()
                if let duration {
                    // On time, rather than at the next tick.
                    let end = DispatchWorkItem { KeepAwake.shared.set(.off) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: end)
                    self.end = end
                }
                if self.repeater == nil {
                    self.repeater = Repeater(seconds: 10, backsOff: false) {
                        DispatchQueue.main.async { KeepAwake.shared.tick() }
                    }
                }
                self.repeater?.start()
            }
        }
        info("keep-awake: \(self.mode.rawValue)\(self.until.map { " until \($0)" } ?? "")")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // Asks macOS for what the mode holds.
    private func request() -> Bool {
        let type = self.mode == .system ? kIOPMAssertionTypePreventUserIdleSystemSleep : kIOPMAssertionTypePreventUserIdleDisplaySleep
        self.assertion = 0
        return IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "macmon: \(self.mode.title)" as CFString, &self.assertion) == kIOReturnSuccess
    }

    // What the app shows must be what macOS holds: a request macOS no longer has (powerd restarted,
    // say) is made again, and a mode that can't be held turns off, which every icon follows.
    public func confirm() {
        guard self.mode != .off, IOPMAssertionCopyProperties(self.assertion)?.takeRetainedValue() == nil else { return }
        error("keep-awake: macOS no longer had the \(self.mode.rawValue) request; asking again")
        if !self.request() { self.set(.off) }
    }

    // Every 10 s while on: the request itself, the end time, the battery floor, and dimming after
    // 30 s without input.
    private func tick() {
        self.confirm()
        guard self.mode != .off else { return }
        if let until = self.until, Date() >= until { return self.set(.off) }
        if self.stopBelowBattery > 0, let level = Self.batteryLevelOnBattery(), level < self.stopBelowBattery {
            info("keep-awake: battery at \(level)%, below \(self.stopBelowBattery)%")
            return self.set(.off)
        }
        if self.mode == .dark, Self.secondsSinceInput() >= 30 { self.dim() }
    }

    // Turns everything off; for quitting and signals.
    public func stop() {
        if self.mode != .off { self.set(.off) }
    }

    // SIGTERM: stop, keeping the mode for the next launch.
    public func stopForRelaunch(now: Date = Date()) {
        if self.mode != .off,
           let data = try? JSONEncoder().encode(Resume(mode: self.mode.rawValue, stopped: now.timeIntervalSince1970, until: self.until?.timeIntervalSince1970)) {
            Store.shared.set(key: Self.resumeKey, value: data)
            info("keep-awake: \(self.mode.rawValue) kept for the next launch")
        }
        self.stop()
    }

    // At launch: the mode a stop for a relaunch kept, if that was recent and its time hasn't run out.
    public func resumeAfterRelaunch(now: Date = Date()) {
        guard let data = Store.shared.data(key: Self.resumeKey) else { return }
        Store.shared.remove(Self.resumeKey)
        guard let (mode, duration) = Self.resumption(data, now: now) else { return }
        info("keep-awake: \(mode.rawValue) put back after a relaunch")
        self.set(mode, for: duration)
    }

    // What a kept mode resumes as: the mode and what's left of its time (nil: until turned off),
    // or nil when it is too old, over, or unreadable.
    public static func resumption(_ data: Data, now: Date) -> (Mode, TimeInterval?)? {
        guard let resume = try? JSONDecoder().decode(Resume.self, from: data),
              let mode = Mode(rawValue: resume.mode), mode != .off else { return nil }
        let age = now.timeIntervalSince1970 - resume.stopped
        guard age >= 0, age < Self.resumeWithin else { return nil }
        guard let until = resume.until else { return (mode, nil) }
        let left = until - now.timeIntervalSince1970
        return left > 0 ? (mode, left) : nil
    }

    private func releaseAll() {
        self.end?.cancel()
        self.end = nil
        self.repeater?.pause()
        if self.assertion != 0 { IOPMAssertionRelease(self.assertion); self.assertion = 0 }
        self.undim()
    }

    // MARK: Brightness

    private func dim() {
        guard let display = Brightness.builtIn, let current = Brightness.get(display), current > 0 else { return }
        // Keep the brightness the user last chose (they may have lit it with the keys since).
        Store.shared.set(key: Self.savedBrightnessKey, value: Int((current * 10_000).rounded()))
        Brightness.set(display, 0)
    }

    private func undim() {
        guard Store.shared.exist(key: Self.savedBrightnessKey) else { return }
        let saved = Float(Store.shared.int(key: Self.savedBrightnessKey, defaultValue: 5_000)) / 10_000
        if let display = Brightness.builtIn, (Brightness.get(display) ?? 0) == 0 {
            Brightness.set(display, saved)
        }
        Store.shared.remove(Self.savedBrightnessKey)
    }

    // MARK: Readings

    private static func secondsSinceInput() -> Double {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        return (value?.doubleValue ?? 0) / 1e9
    }

    // The battery percent while running on it; nil on power or without a battery.
    private static func batteryLevelOnBattery() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) == kIOPSBatteryPowerValue,
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return current * 100 / max
        }
        return nil
    }
}

// The built-in display's brightness, through the private DisplayServices framework (looked up at
// runtime; without it the dark mode is hidden).
private enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let functions: (get: Get, set: Set)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let get = dlsym(handle, "DisplayServicesGetBrightness"),
              let set = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return (unsafeBitCast(get, to: Get.self), unsafeBitCast(set, to: Set.self))
    }()

    static var builtIn: CGDirectDisplayID? {
        guard self.functions != nil else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 && self.get($0) != nil }
    }

    static func get(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        guard let functions = self.functions, functions.get(display, &value) == 0 else { return nil }
        return value
    }

    static func set(_ display: CGDirectDisplayID, _ value: Float) {
        _ = self.functions?.set(display, value)
    }
}
