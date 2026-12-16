// swiftlint:disable file_length

import Cocoa
import Synchronization
import ServiceManagement
import UserNotifications
import WebKit
import Metal
import IOKit.pwr_mgt
import WidgetKit

nonisolated public let machHostPort: mach_port_t = mach_host_self()

// Whether the app opens at login: registered with SMAppService, or started by a launch agent the
// user's configuration declares (home-manager's, say). The agent sets MACMON_LAUNCH_AGENT to its
// label; the app remembers it, so it knows it's managed even when opened from Finder, for as long
// as the agent's plist is installed.
public enum LaunchAtLogin {
    private static let agentKey = "LaunchAtLogin_agent"

    // Whether this process was started by that launch agent (not opened from Finder).
    public static var startedByAgent: Bool {
        !(ProcessInfo.processInfo.environment["MACMON_LAUNCH_AGENT"] ?? "").isEmpty
    }

    // The launch agent that starts the app, when one does.
    public static let agent: String? = {
        if let label = ProcessInfo.processInfo.environment["MACMON_LAUNCH_AGENT"], !label.isEmpty {
            Store.shared.set(key: agentKey, value: label)
            return label
        }
        guard Store.shared.exist(key: agentKey) else { return nil }
        let label = Store.shared.string(key: agentKey, defaultValue: "")
        let plist = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
        if !label.isEmpty && FileManager.default.fileExists(atPath: plist.path) { return label }
        Store.shared.remove(agentKey)
        return nil
    }()

    // With a launch agent, a login item would start a second copy: drop it.
    public static func dropLoginItemIfManaged() {
        // Only the installed copy asks: asking moves macOS's record to the copy that asks.
        guard let agent, SMCHelper.atPlace, SMAppService.mainApp.status == .enabled else { return }
        info("started by the launch agent \(agent); removing the login item")
        try? SMAppService.mainApp.unregister()
    }

    public static var isEnabled: Bool {
        get { agent != nil || (SMCHelper.atPlace && SMAppService.mainApp.status == .enabled) }
        set {
            guard agent == nil, SMCHelper.atPlace else { return }
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                error_msg("failed to \(newValue ? "enable" : "disable") launch at login: \(error.localizedDescription)")
            }
        }
    }
}

nonisolated public protocol KeyValue_p {
    var key: String { get }
    var value: String { get }
}

nonisolated public struct KeyValue_t: KeyValue_p, Codable {
    public let key: String
    public let value: String
    public let additional: Any?
    
    private enum CodingKeys: String, CodingKey {
        case key, value
    }
    
    public init(key: String, value: String, additional: Any? = nil) {
        self.key = key
        self.value = value
        self.additional = additional
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try container.decode(String.self, forKey: .key)
        self.value = try container.decode(String.self, forKey: .value)
        self.additional = nil
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.key, forKey: .key)
        try container.encode(self.value, forKey: .value)
    }
}

nonisolated public struct Units {
    public let bytes: Int64
    
    public init(bytes: Int64) {
        self.bytes = bytes
    }
    
    public var kilobytes: Double {
        return Double(self.bytes) / 1_000
    }
    public var megabytes: Double {
        return self.kilobytes / 1_000
    }
    public var gigabytes: Double {
        return self.megabytes / 1_000
    }
    public var terabytes: Double {
        return self.gigabytes / 1_000
    }
    
    public func getReadableTuple(base: DataSizeBase = .byte, unit: String = NetworkSpeedUnitAuto) -> (String, String) {
        let stringBase = base == .byte ? "B" : "b"
        let multiplier: Double = base == .byte ? 1 : 8
        
        if let fixedUnit = networkSpeedSizeUnit(from: unit), let speedPrefix = networkSpeedPrefix(from: unit) {
            let value = self.toUnit(fixedUnit) * multiplier
            return (self.formatSpeedValue(value), "\(speedPrefix)\(stringBase)/s")
        }
        
        let value: Double = Double(self.bytes) * multiplier
        switch value {
        case ..<1_000:
            return ("0", "K\(stringBase)/s")
        case 1_000..<1_000_000:
            return (String(format: "%.0f", value/1_000), "K\(stringBase)/s")
        case 1_000_000..<100_000_000:
            return (String(format: "%.1f", value/1_000_000), "M\(stringBase)/s")
        case 100_000_000..<1_000_000_000:
            return (String(format: "%.0f", value/1_000_000), "M\(stringBase)/s")
        case 1_000_000_000..<1_000_000_000_000:
            return (String(format: "%.1f", value/1_000_000_000), "G\(stringBase)/s")
        default:
            return (String(format: "%.1f", value/1_000_000_000_000), "T\(stringBase)/s")
        }
    }
    
    public func getReadableSpeed(base: DataSizeBase = .byte, unit: String = NetworkSpeedUnitAuto, omitUnits: Bool = false) -> String {
        let readable = self.getReadableTuple(base: base, unit: unit)
        return omitUnits ? readable.0 : "\(readable.0) \(readable.1)"
    }
    
    public func getReadableMemory(style: ByteCountFormatter.CountStyle = .file) -> String {
        return FormatterCache.shared.readableMemory(Int64(self.bytes), style: style)
    }
    
    public func toUnit(_ unit: SizeUnit) -> Double {
        switch unit {
        case .KB: return self.kilobytes
        case .MB: return self.megabytes
        case .GB: return self.gigabytes
        case .TB: return self.terabytes
        default: return Double(self.bytes)
        }
    }
    
    private func formatSpeedValue(_ value: Double) -> String {
        return FormatterCache.shared.decimal(value, fractionDigits: 2) ?? String(format: "%.2f", value)
    }
}

nonisolated public struct DiskSize {
    public let value: Int64
    
    public init(_ size: Int64) {
        self.value = size
    }
    
    public var kilobytes: Double {
        return Double(self.value) / 1_000
    }
    public var megabytes: Double {
        return self.kilobytes / 1_000
    }
    public var gigabytes: Double {
        return self.megabytes / 1_000
    }
    public var terabytes: Double {
        return self.gigabytes / 1_000
    }
    
    public func getReadableMemory() -> String {
        switch self.value {
        case 0..<1_000:
            return "0 KB"
        case 1_000..<(1_000 * 1_000):
            return String(format: "%.0f KB", self.kilobytes)
        case 1_000..<(1_000 * 1_000 * 1_000):
            return String(format: "%.0f MB", self.megabytes)
        case 1_000..<(1_000 * 1_000 * 1_000 * 1_000):
            return String(format: "%.1f GB", self.gigabytes)
        case (1_000 * 1_000 * 1_000 * 1_000)...Int64.max:
            return String(format: "%.1f TB", self.terabytes)
        default:
            return String(format: "%.0f KB", self.kilobytes)
        }
    }
}

public class LabelField: NSTextField {
    public init(frame: NSRect = NSRect.zero, _ label: String = "", size: CGFloat = 12) {
        super.init(frame: frame)
        
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.wantsLayer = true
        self.backgroundColor = .clear
        self.canDrawSubviewsIntoLayer = true
        
        self.stringValue = label
        self.textColor = .secondaryLabelColor
        self.alignment = .natural
        self.font = NSFont.systemFont(ofSize: size, weight: .regular)
        
        self.cell?.truncatesLastVisibleLine = true
        self.cell?.usesSingleLineMode = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public class ValueField: NSTextField {
    public init(frame: NSRect = NSRect.zero, _ value: String = "", size: CGFloat = 13) {
        super.init(frame: frame)
        
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.wantsLayer = true
        self.backgroundColor = .clear
        self.canDrawSubviewsIntoLayer = true
        
        self.stringValue = value
        self.textColor = .textColor
        self.alignment = .trailing
        self.font = NSFont.systemFont(ofSize: size, weight: .medium)
        
        self.cell?.usesSingleLineMode = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public var isRTL: Bool {
    NSApp.userInterfaceLayoutDirection == .rightToLeft
}

public extension NSTextAlignment {
    static var trailing: NSTextAlignment {
        isRTL ? .left : .right
    }
}

public extension NSBezierPath {
    func addArrow(start: CGPoint, end: CGPoint, pointerLineLength: CGFloat, arrowAngle: CGFloat) {
        self.move(to: start)
        self.line(to: end)
        
        let startEndAngle = atan((end.y - start.y) / (end.x - start.x)) + ((end.x - start.x) < 0 ? CGFloat(Double.pi) : 0)
        let arrowLine1 = CGPoint(
            x: end.x + pointerLineLength * cos(CGFloat(Double.pi) - startEndAngle + arrowAngle),
            y: end.y - pointerLineLength * sin(CGFloat(Double.pi) - startEndAngle + arrowAngle)
        )
        let arrowLine2 = CGPoint(
            x: end.x + pointerLineLength * cos(CGFloat(Double.pi) - startEndAngle - arrowAngle),
            y: end.y - pointerLineLength * sin(CGFloat(Double.pi) - startEndAngle - arrowAngle)
        )
        
        self.line(to: arrowLine1)
        self.move(to: end)
        self.line(to: arrowLine2)
    }
}

nonisolated public extension Array where Element: Hashable {
    func difference(from other: [Element]) -> [Element] {
        let thisSet = Set(self)
        let otherSet = Set(other)
        return Array(thisSet.symmetricDifference(otherSet))
    }
}

public func toggleNSControlState(_ control: NSControl?, state: NSControl.StateValue) {
    if let checkbox = control as? NSSwitch {
        checkbox.state = state
    }
}

public func showNotification(title: String, subtitle: String? = nil, userInfo: [AnyHashable: Any] = [:], delegate: UNUserNotificationCenterDelegate? = nil) -> String {
    let id = UUID().uuidString
    
    let content = UNMutableNotificationContent()
    content.title = title
    if let value = subtitle {
        content.subtitle = value
    }
    content.userInfo = userInfo
    content.sound = UNNotificationSound.default
    
    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    let center = UNUserNotificationCenter.current()
    center.delegate = delegate
    
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    center.add(request) { (error: Error?) in
        if let err = error {
            print(err)
        }
    }
    
    return id
}

public func removeNotification(_ id: String) {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [id])
}

nonisolated public struct TopProcess: Codable, Process_p, Sendable {
    public var pid: Int
    public var name: String
    public var usage: Double
    public var memory: Double? = nil // bytes, where the reader provides it (e.g. GPU memory)
    @MainActor public var icon: NSImage {
        ProcessIconCache.shared.icon(for: self.pid)
    }
    
    public init(pid: Int, name: String, usage: Double) {
        self.pid = pid
        self.name = name
        self.usage = usage
    }
}

public nonisolated func fetchIOService(_ name: String) -> [NSDictionary]? {
    var iterator: io_iterator_t = io_iterator_t()
    var obj: io_registry_entry_t = 1
    var list: [NSDictionary] = []
    
    let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator)
    if result != kIOReturnSuccess {
        print("Error IOServiceGetMatchingServices(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        return nil
    }
    
    while obj != 0 {
        obj = IOIteratorNext(iterator)
        if let props = getIOProperties(obj) {
            list.append(props)
        }
        IOObjectRelease(obj)
    }
    IOObjectRelease(iterator)
    
    return list.isEmpty ? nil : list
}

public nonisolated func getIOProperties(_ entry: io_registry_entry_t) -> NSDictionary? {
    var properties: Unmanaged<CFMutableDictionary>? = nil
    
    if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) != kIOReturnSuccess {
        return nil
    }
    
    defer {
        properties?.release()
    }
    
    return properties?.takeUnretainedValue()
}

internal nonisolated func getIOName(_ entry: io_registry_entry_t) -> String? {
    let pointer = UnsafeMutablePointer<io_name_t>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    
    let result = IORegistryEntryGetName(entry, pointer)
    if result != kIOReturnSuccess {
        print("Error IORegistryEntryGetName(): " + (String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error"))
        return nil
    }
    
    return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
}

internal nonisolated func convertCFDataToArr(_ data: CFData, _ isM4OrLater: Bool = false) -> [Int32] {
    let length = CFDataGetLength(data)
    var bytes = [UInt8](repeating: 0, count: length)
    CFDataGetBytes(data, CFRange(location: 0, length: length), &bytes)
    
    var multiplier: UInt32 = 1000 * 1000
    if isM4OrLater {
        multiplier = 1000
    }
    
    var arr: [Int32] = []
    var chunks = stride(from: 0, to: bytes.count, by: 8).map { Array(bytes[$0..<min($0 + 8, bytes.count)])}
    for chunk in chunks {
        let v = UInt32(chunk[0]) | UInt32(chunk[1]) << 8 | UInt32(chunk[2]) << 16 | UInt32(chunk[3]) << 24
        arr.append(Int32(v / multiplier))
    }
    bytes.removeAll()
    chunks.removeAll()
    
    return arr
}

public class ColorView: NSView {
    public var inactiveColor: NSColor = NSColor.lightGray.withAlphaComponent(0.75)
    
    private var color: NSColor
    private var state: Bool
    
    public init(frame: NSRect = NSRect.zero, color: NSColor, state: Bool = false, radius: CGFloat = 2) {
        self.color = color
        self.state = state
        
        super.init(frame: frame)
        
        self.wantsLayer = true
        self.layer?.backgroundColor = (state ? self.color : self.inactiveColor).cgColor
        self.layer?.cornerRadius = radius
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setState(_ newState: Bool) {
        if newState != self.state {
            self.layer?.backgroundColor = (newState ? self.color : self.inactiveColor).cgColor
            self.state = newState
        }
    }
    
    public func setColor(_ newColor: NSColor) {
        guard self.color != newColor else { return }
        self.color = newColor
        self.layer?.backgroundColor = newColor.cgColor
    }
}

public nonisolated func localizedString(_ key: String, _ params: String..., comment: String = "") -> String {
    var string = NSLocalizedString(key, comment: comment)
    if !params.isEmpty {
        for (index, param) in params.enumerated() {
            string = string.replacingOccurrences(of: "%\(index)", with: param)
        }
    }
    return string
}

nonisolated public extension UnitTemperature {
    private static let systemLock = NSLock()
    // Guarded by systemLock.
    nonisolated(unsafe) private static var systemCache: UnitTemperature? = nil
    nonisolated(unsafe) private static let localeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: nil) { _ in
        UnitTemperature.systemLock.lock()
        UnitTemperature.systemCache = nil
        UnitTemperature.systemLock.unlock()
    }
    
    static var system: UnitTemperature {
        _ = self.localeObserver
        self.systemLock.lock()
        defer { self.systemLock.unlock() }
        if let cached = self.systemCache {
            return cached
        }
        let measureFormatter = MeasurementFormatter()
        let measurement = Measurement(value: 0, unit: UnitTemperature.celsius)
        let unit: UnitTemperature = measureFormatter.string(from: measurement).hasSuffix("C") ? .celsius : .fahrenheit
        self.systemCache = unit
        return unit
    }
    
    static var current: UnitTemperature {
        // Keys match the TemperatureUnits options in the settings UI.
        switch Store.shared.string(key: "temperature_units", defaultValue: "system") {
        case "celsius": return .celsius
        case "fahrenheit": return .fahrenheit
        default: return .system
        }
    }
}

public nonisolated func temperature(_ value: Double, defaultUnit: UnitTemperature = UnitTemperature.celsius, fractionDigits: Int = 0) -> String {
    var measurement = Measurement(value: value, unit: defaultUnit)
    measurement.convert(to: UnitTemperature.current)
    
    return FormatterCache.shared.temperature(measurement, fractionDigits: fractionDigits)
}

public nonisolated func sysctlByName(_ name: String) -> Int64 {
    var num: Int64 = 0
    var size = MemoryLayout<Int64>.size
    
    if sysctlbyname(name, &num, &size, nil, 0) != 0 {
        print(POSIXError.Code(rawValue: errno).map { POSIXError($0) } ?? CocoaError(.fileReadUnknown))
    }
    
    return num
}

internal class WidgetLabelView: NSView {
    private var title: String
    
    internal init(_ title: String, height: CGFloat) {
        self.title = title
        
        super.init(frame: NSRect(
            x: 0,
            y: 0,
            width: 6,
            height: height
        ))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let stringAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 7, weight: .regular),
            NSAttributedString.Key.foregroundColor: NSColor.textColor,
            NSAttributedString.Key.paragraphStyle: style
        ]
        
        let title = String(self.title.prefix(3)).uppercased().reversed()
        let letterHeight = self.frame.height / 3
        let letterWidth: CGFloat = self.frame.height / CGFloat(title.count)
        
        var yMargin: CGFloat = 0
        for char in title {
            let rect = CGRect(x: 0, y: yMargin, width: letterWidth, height: letterHeight-1)
            let str = NSAttributedString.init(string: "\(char)", attributes: stringAttributes)
            str.draw(with: rect)
            yMargin += letterHeight
        }
    }
}

public enum SMCHelperInstallState {
    case enabled
    case requiresApproval
    case failed
}

public class SMCHelper {
    public static let shared = SMCHelper()
    
    private let id: String = "net.breatheoften.macstats.SMC.Helper"
    private let plistName: String = "net.breatheoften.macstats.SMC.Helper.plist"
    
    // Only the installed copy talks to macOS about the helper's registration. macOS files the
    // helper under the copy of the app that last did, and launchd starts it from inside that copy:
    // a test or measurement copy, deleted after its run, left the helper unable to start for hours
    // (Dec 2026). Every other copy just uses the helper the installed one registered.
    public static let place = URL(fileURLWithPath: "/Applications/macmon.app")
    public static var atPlace: Bool {
        Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path == SMCHelper.place.path
    }

    // Installed and enabled; away from the place, whether the helper answers (at most 2 s).
    public var isInstalled: Bool {
        guard Self.atPlace else { return PrivilegedHelper.shared.version() != nil }
        return SMAppService.daemon(plistName: self.plistName).status == .enabled
    }
    
    public var requiresApproval: Bool {
        guard Self.atPlace else { return false }
        return SMAppService.daemon(plistName: self.plistName).status == .requiresApproval
    }
    
    public func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
    
    private var connection: NSXPCConnection? = nil
    
    public func isActive() -> Bool {
        return self.connection != nil
    }
    
    // The app assumes the helper is installed: call at launch. Registers it if needed and reports
    // whether it is running, waiting for the user's approval in Login Items, or failed.
    public func ensureInstalled(completion: @escaping @MainActor (SMCHelperInstallState) -> Void = { _ in }) {
        guard Self.atPlace else {
            info("not the installed copy (\(Bundle.main.bundlePath)): leaving the helper's registration alone")
            completion(.enabled)
            return
        }
        switch SMAppService.daemon(plistName: self.plistName).status {
        case .enabled:
            // Enabled isn't the same as running: launchd may be unable to start it (a registration
            // that moved). One that doesn't answer twice, 3 s apart, is registered again from here.
            DispatchQueue.global(qos: .utility).async {
                var running = PrivilegedHelper.shared.version()
                if running == nil {
                    Thread.sleep(forTimeInterval: 3)
                    running = PrivilegedHelper.shared.version()
                }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if let running { SMCHelper.shared.restartIfOutdated(running) } else { SMCHelper.shared.reregister() }
                } }
            }
            completion(.enabled)
        case .requiresApproval:
            completion(.requiresApproval)
        default:
            self.install(completion: completion)
        }
    }
    
    // launchd runs the helper straight from this app bundle, so an app update already ships the new
    // binary. If an older copy is still running, drop our connection so it exits when idle; the next
    // request launches the bundled version.
    private func restartIfOutdated(_ running: String) {
        guard let bundled = Self.bundledVersion, running != bundled else { return }
        print("helper \(running) is older than the bundled \(bundled); restarting it")
        self.connection?.invalidate()
        self.connection = nil
    }

    // The version of the helper inside this copy of the app.
    public static var bundledVersion: String? {
        let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/net.breatheoften.macstats.SMC.Helper")
        return (CFBundleCopyInfoDictionaryForURL(helperURL as CFURL) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    // Unregisters and registers the helper again, from the installed copy. macOS finishes removing
    // the old registration after unregister's reply (a register 50 ms later failed), so registering
    // waits a second and tries up to five times, a second apart.
    private func reregister() {
        error("helper is enabled but doesn't answer; registering it again from \(Bundle.main.bundlePath)")
        SMAppService.daemon(plistName: self.plistName).unregister { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated {
                SMCHelper.shared.register(attempt: 1)
            } }
        }
    }

    private func register(attempt: Int) {
        self.install { state in
            guard state == .failed, attempt < 5 else {
                info("helper registered again: \(state) (attempt \(attempt))")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated {
                SMCHelper.shared.register(attempt: attempt + 1)
            } }
        }
    }
    
    public func install(completion: @escaping @MainActor (_ state: SMCHelperInstallState) -> Void) {
        do {
            let service = SMAppService.daemon(plistName: self.plistName)
            if service.status == .enabled {
                completion(.enabled)
                return
            }
            
            do {
                try service.register()
            } catch {
                print("failed to register SMC helper daemon: \(error.localizedDescription)")
                if service.status == .requiresApproval {
                    print("SMC helper requires approval in System Settings > Login Items")
                    completion(.requiresApproval)
                    return
                }
                print("resetting and retrying")
                try? service.unregister()
                do {
                    try service.register()
                } catch {
                    print("failed to register SMC helper daemon after reset: \(error.localizedDescription)")
                    if service.status == .requiresApproval {
                        print("SMC helper requires approval in System Settings > Login Items")
                        completion(.requiresApproval)
                        return
                    }
                    completion(.failed)
                    return
                }
            }
            
            switch service.status {
            case .enabled:
                completion(.enabled)
            case .requiresApproval:
                print("SMC helper requires approval in System Settings > Login Items")
                completion(.requiresApproval)
            default:
                completion(.failed)
            }
        }
    }
    
    private func helperConnection() -> NSXPCConnection? {
        guard self.connection == nil else {
            return self.connection
        }
        
        let connection = NSXPCConnection(machServiceName: "net.breatheoften.macstats.SMC.Helper", options: .privileged)
        connection.exportedObject = self
        connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.connection = nil } }
        }
        
        self.connection = connection
        self.connection?.resume()
        
        return self.connection
    }
    
    private func helper(_ completion: ((Bool) -> Void)?) -> HelperProtocol? {
        guard let helper = self.helperConnection() else {
            completion?(false)
            return nil
        }
        guard let service = helper.remoteObjectProxyWithErrorHandler({ error in
            print(error)
            completion?(false)
        }) as? HelperProtocol else {
            completion?(false)
            return nil
        }
        return service
    }
    
    public func uninstall(silent: Bool = false, completion: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard Self.atPlace else { return completion(false) }
        SMAppService.daemon(plistName: self.plistName).unregister { error in
            let message = error?.localizedDescription
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if let message {
                    print("failed to unregister SMC helper daemon: \(message)")
                    completion(false)
                    return
                }
                self.connection?.invalidate()
                self.connection = nil
                if !silent {
                    NotificationCenter.default.post(name: .helperState, object: nil, userInfo: ["state": false])
                }
                completion(true)
            } }
        }
    }
}

internal func grayscaleImage(_ image: NSImage) -> NSImage? {
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(ceil(image.size.width * scale)),
        pixelsHigh: Int(ceil(image.size.height * scale)),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        return nil
    }
    bitmap.size = image.size
    
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(bitmap.pixelsWide) / image.size.width, y: CGFloat(bitmap.pixelsHigh) / image.size.height)
    image.draw(in: NSRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    
    guard let grayscale = bitmap.converting(to: .genericGray, renderingIntent: .default) else {
        return nil
    }
    grayscale.size = image.size
    let greyImage = NSImage(size: image.size)
    greyImage.addRepresentation(grayscale)
    
    return greyImage
}

public class EmptyView: NSStackView {
    public init(height: CGFloat = 120, isHidden: Bool = false, msg: String) {
        super.init(frame: NSRect())
        
        if height != 0 {
            self.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        
        self.translatesAutoresizingMaskIntoConstraints = true
        self.orientation = .vertical
        self.distribution = .fillEqually
        self.isHidden = isHidden
        self.identifier = NSUserInterfaceItemIdentifier(rawValue: "emptyView")
        
        let textView: NSTextView = NSTextView()
        if height != 0 {
            textView.heightAnchor.constraint(equalToConstant: ((height)/2)+6).isActive = true
        }
        textView.alignment = .center
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.string = msg
        
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(textView)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

internal func saveNSStatusItemPosition(id: String) {
    guard let position = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position \(id)") as? NSNumber else { return }
    Store.shared.set(key: "NSStatusItem Restore Position \(id)", value: position.intValue)
}
internal func restoreNSStatusItemPosition(id: String) {
    let prevPosition = Store.shared.int(key: "NSStatusItem Restore Position \(id)", defaultValue: -1)
    if prevPosition != -1 {
        Store.shared.set(key: "NSStatusItem Preferred Position \(id)", value: prevPosition)
        Store.shared.remove("NSStatusItem Restore Position \(id)")
    }
}

public class AppIcon: NSImageView {
    public static let size: CGSize = CGSize(width: 16, height: 16)
    
    public init() {
        super.init(frame: NSRect(x: 0, y: 3, width: AppIcon.size.width, height: AppIcon.size.height))
        
        self.image = NSImage(named: NSImage.Name("MenuBarIcon"))
        self.imageScaling = .scaleProportionallyDown
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

public func controlState(_ sender: NSControl) -> Bool {
    let state: NSControl.StateValue = sender is NSSwitch ? (sender as! NSSwitch).state : .off
    return state == .on
}

public enum IconScale {
    case small, medium, large, xlarge
}

public func iconFromSymbol(name: String, scale: IconScale) -> NSImage {
    let config: NSImage.SymbolConfiguration
    switch scale {
    case .small:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .small)
    case .medium:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .medium)
    case .large:
        config = NSImage.SymbolConfiguration(textStyle: .body, scale: .large)
    case .xlarge:
        config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular, scale: .large)
    }
    if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil), let icon = symbol.withSymbolConfiguration(config) {
        return icon
    }
    return NSImage()
}

public nonisolated func showAlert(_ message: String, _ information: String? = nil, _ style: NSAlert.Style = .informational) {
    @MainActor func show() {
        let alert = NSAlert()
        alert.messageText = message
        if let information = information {
            alert.informativeText = information
        }
        alert.addButton(withTitle: "OK")
        alert.alertStyle = style
        alert.runModal()
    }
    if Thread.isMainThread {
        MainActor.assumeIsolated { show() }
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated { show() } }
    }
}

var isDarkMode: Bool {
    switch NSAppearance.currentDrawing().name {
    case .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
        return true
    default:
        return false
    }
}

private class PreferencesSeparator: NSView {
    public init() {
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
        self.heightAnchor.constraint(equalToConstant: 1).isActive = true
        self.identifier = NSUserInterfaceItemIdentifier("PreferencesSeparator")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func updateLayer() {
        self.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.05).cgColor
    }
}

public func restartApp(_ sender: Any, afterDelay seconds: TimeInterval = 0.5) -> Never {
    let task = Process()
    task.launchPath = "/bin/sh"
    task.arguments = ["-c", "sleep \(seconds); open \"$1\"", "stats-restart", Bundle.main.bundlePath]
    task.launch()
    NSApp.terminate(sender)
    exit(0)
}

public class HelpHUD: NSPanel {
    private let text: String
    
    public init(_ text: String, origin: CGPoint = CGPoint(x: 0, y: 0), size: CGSize = CGSize(width: 420, height: 300)) {
        self.text = text
        super.init(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.hudWindow, .utilityWindow, .titled, .closable],
            backing: .buffered, defer: false
        )
        self.isFloatingPanel = true
        self.isMovableByWindowBackground = true
        self.level = .floating
        self.title = "Help"
    }
    
    public func show() {
        if self.contentView as? WKWebView == nil {
            let webView = WKWebView()
            webView.underPageBackgroundColor = .clear
            let style = """
            :root { color-scheme: light dark; }
            body {
                margin: 10px;
                font-family: -apple-system, 'Helvetica Neue', sans-serif;
                color: #000000;
            }
            @media (prefers-color-scheme: dark) {
                body { color: #ffffff; }
            }
            """
            webView.loadHTMLString("<html><head><style>\(style)</style></head><body>\(self.text)</body></html>", baseURL: nil)
            self.contentView = webView
        }
        
        self.makeKeyAndOrderFront(self)
        self.center()
    }
}

public class CPUStressTest {
    private let running = RunFlag()
    public var isRunning: Bool { self.running.isSet }
    
    private let type: coreType
    private var workers: [DispatchWorkItem] = []
    private let queue: DispatchQueue
    private let qos: qos_class_t
    
    public init(type: coreType) {
        self.type = type
        switch type {
        case .efficiency:
            self.queue = DispatchQueue.global(qos: .background)
            self.qos = QOS_CLASS_BACKGROUND
        case .performance where (SystemKit.shared.device.info.cpu?.sCores ?? 0) > 0:
            self.queue = DispatchQueue.global(qos: .utility)
            self.qos = QOS_CLASS_UTILITY
        default:
            self.queue = DispatchQueue.global(qos: .userInteractive)
            self.qos = QOS_CLASS_USER_INTERACTIVE
        }
    }
    
    public func start() {
        guard !self.isRunning else { return }
        self.running.set(true)
        
        let cpu = SystemKit.shared.device.info.cpu
        let count: Int
        switch self.type {
        case .efficiency: count = Int(cpu?.eCores ?? 2)
        case .super: count = Int(cpu?.sCores ?? 0)
        case .performance: count = Int(cpu?.pCores ?? 4) + Int(cpu?.sCores ?? 0)
        default: count = Int(cpu?.pCores ?? 4)
        }
        self.workers.removeAll()
        
        let running = self.running, qos = self.qos
        for _ in 0..<count {
            let worker = DispatchWorkItem {
                CPUStressTest.test(qos: qos, running: running)
            }
            self.workers.append(worker)
            self.queue.async(execute: worker)
        }
    }
    
    public func stop() {
        self.running.set(false)
        self.workers.forEach { $0.cancel() }
        self.workers.removeAll()
    }
    
    nonisolated private static func test(qos: qos_class_t, running: RunFlag) {
        pthread_set_qos_class_self_np(qos, 0)
        var x: Double = 1.0
        while running.isSet {
            x = sin(x) + cos(x)
            if x > 100000 { x = 1.0 }
            OSMemoryBarrier()
        }
    }
}

public class GPUStressTest {
    private let running = RunFlag()
    public var isRunning: Bool { self.running.isSet }
    
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let dataSize = 50_000_000 // Large data size for GPU workload
    private var bufferA: MTLBuffer?
    private var bufferB: MTLBuffer?
    private var bufferC: MTLBuffer?
    
    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return nil
        }
        
        self.device = device
        self.commandQueue = queue
        
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void full_load_kernel(const device float* inA [[buffer(0)]],
                                      const device float* inB [[buffer(1)]],
                                      device float* outC [[buffer(2)]],
                                      uint id [[thread_position_in_grid]]) {
            outC[id] = (inA[id] * inB[id]) + sin(inA[id]) + cos(inB[id]) + tan(inA[id]) + log(inB[id]);
        }
        """
        
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let function = library.makeFunction(name: "full_load_kernel")!
            self.pipeline = try device.makeComputePipelineState(function: function)
        } catch {
            return nil
        }
    }
    
    private func allocateMemory() {
        guard self.bufferA == nil, self.bufferB == nil, self.bufferC == nil else { return }
        
        self.bufferA = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        self.bufferB = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        self.bufferC = self.device.makeBuffer(length: self.dataSize * MemoryLayout<Float>.size, options: .storageModeShared)
        
        let dataA = [Float](repeating: 1.0, count: self.dataSize)
        let dataB = [Float](repeating: 2.0, count: self.dataSize)
        
        memcpy(self.bufferA?.contents(), dataA, dataA.count * MemoryLayout<Float>.size)
        memcpy(self.bufferB?.contents(), dataB, dataB.count * MemoryLayout<Float>.size)
    }
    
    private func freeMemory() {
        self.bufferA = nil
        self.bufferB = nil
        self.bufferC = nil
    }
    
    public func start() {
        guard !self.isRunning else { return }
        self.allocateMemory()
        guard let a = self.bufferA, let b = self.bufferB, let c = self.bufferC else { return }
        self.running.set(true)
        // The worker keeps its own references to the buffers, so stop() can release ours safely.
        let work = GPUStressWork(queue: self.commandQueue, pipeline: self.pipeline, buffers: (a, b, c), count: self.dataSize, running: self.running)
        DispatchQueue.global(qos: .userInitiated).async { work.run() }
    }
    
    public func stop() {
        self.running.set(false)
        self.freeMemory()
    }
    

}

// A thread-safe on/off flag for background loops.
nonisolated public final class RunFlag: Sendable {
    private let value = Atomic<Bool>(false)
    public init() {}
    public var isSet: Bool { self.value.load(ordering: .acquiring) }
    public func set(_ newValue: Bool) { self.value.store(newValue, ordering: .releasing) }
}

// The GPU stress loop. Metal command queues, pipeline states and buffers are safe to use from any
// thread; this object is only used by the one worker it is handed to.
nonisolated private final class GPUStressWork: @unchecked Sendable {
    let commandQueue: MTLCommandQueue
    let pipeline: MTLComputePipelineState
    let buffers: (MTLBuffer, MTLBuffer, MTLBuffer)
    let count: Int
    let running: RunFlag
    
    init(queue: MTLCommandQueue, pipeline: MTLComputePipelineState, buffers: (MTLBuffer, MTLBuffer, MTLBuffer), count: Int, running: RunFlag) {
        self.commandQueue = queue
        self.pipeline = pipeline
        self.buffers = buffers
        self.count = count
        self.running = running
    }
    
    func run() {
        let threadGroupSize = MTLSize(width: 256, height: 1, depth: 1)
        let gridSize = MTLSize(width: self.count, height: 1, depth: 1)
        
        while self.running.isSet {
            guard let commandBuffer = self.commandQueue.makeCommandBuffer(),
                  let commandEncoder = commandBuffer.makeComputeCommandEncoder(),
                  case let (bufferA, bufferB, bufferC) = self.buffers else {
                break
            }
            
            commandEncoder.setComputePipelineState(self.pipeline)
            commandEncoder.setBuffer(bufferA, offset: 0, index: 0)
            commandEncoder.setBuffer(bufferB, offset: 0, index: 1)
            commandEncoder.setBuffer(bufferC, offset: 0, index: 2)
            commandEncoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadGroupSize)
            commandEncoder.endEncoding()
            commandBuffer.commit()
            
            commandBuffer.waitUntilCompleted()
        }
    }
}

// UserDefaults is documented as thread-safe but not marked Sendable in the SDK.
nonisolated private struct SendableDefaults: @unchecked Sendable {
    let value: UserDefaults
    func bool(forKey key: String) -> Bool { self.value.bool(forKey: key) }
    func data(forKey key: String) -> Data? { self.value.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { self.value.set(data, forKey: key) }
}

// Desktop-widget data publishing. All mutable state is confined to `queue`.
nonisolated public final class SystemWidgetUpdates: @unchecked Sendable {
    public static let shared = SystemWidgetUpdates()
    
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.SystemWidgetUpdates", qos: .utility)
    private let encoder = JSONEncoder()
    private let interval: TimeInterval
    private var pending: [String: @Sendable () -> [String]] = [:]
    private var configuredKinds: Set<String> = []
    private var nextConfigurationCheck: TimeInterval = 0
    private var checkingConfigurations = false
    
    init(interval: TimeInterval = 5) {
        self.interval = interval
        self.encoder.outputFormatting = .sortedKeys
    }
    
    public func update<T: Encodable & Sendable>(_ value: T, key: String, kinds: [String], defaults: UserDefaults?) {
        guard let defaults = defaults.map(SendableDefaults.init) else { return }
        self.queue.async {
            guard defaults.bool(forKey: "systemWidgetsUpdates_state") else { return }
            self.refreshConfigurations()
            guard !self.activeKinds(kinds, defaults: defaults).isEmpty else { return }
            
            let schedule = self.pending.isEmpty
            self.pending[key] = {
                guard defaults.bool(forKey: "systemWidgetsUpdates_state") else { return [] }
                let activeKinds = self.activeKinds(kinds, defaults: defaults)
                guard !activeKinds.isEmpty, let data = try? self.encoder.encode(value), data != defaults.data(forKey: key) else { return [] }
                defaults.set(data, forKey: key)
                return activeKinds
            }
            if schedule {
                self.queue.asyncAfter(deadline: .now() + self.interval) {
                    self.flush()
                }
            }
        }
    }
    
    private func activeKinds(_ kinds: [String], defaults: SendableDefaults) -> [String] {
        kinds.filter { self.configuredKinds.contains($0) || SystemWidgetUpdates.isWidgetActive(defaults.value, [$0]) }
    }
    
    private func refreshConfigurations() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !self.checkingConfigurations, now >= self.nextConfigurationCheck else { return }
        self.checkingConfigurations = true
        self.nextConfigurationCheck = now + 60
        WidgetCenter.shared.getCurrentConfigurations { result in
            self.queue.async {
                self.checkingConfigurations = false
                if case let .success(configurations) = result {
                    self.configuredKinds = Set(configurations.map { $0.kind })
                }
            }
        }
    }
    
    private func flush() {
        let updates = self.pending
        self.pending.removeAll(keepingCapacity: true)
        var kinds: Set<String> = []
        for update in updates.values {
            kinds.formUnion(update())
        }
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }
    
    static func isWidgetActive(_ defaults: UserDefaults?, _ widgets: [String]) -> Bool {
        for name in widgets {
            guard let lastUpdate = defaults?.double(forKey: name) else { return false }
            let timeSinceUpdate = Date().timeIntervalSince1970 - lastUpdate
            if timeSinceUpdate < 60 {
                return true
            }
        }
        return false
    }
}

