import Cocoa
import CoreServices
import ImageIO
import Observation
import UniformTypeIdentifiers

// fork: copies each new screenshot to the clipboard as soon as macOS saves it. The second exception
// to "observe, never control" (CLAUDE.md invariant 9), and the only file that writes the clipboard
// on its own (the provable check `invariants` enforces it); a user's click elsewhere may still copy.
//
// macOS reports changes to the screenshot folder as they happen (FSEvents, file events, no
// latency), so nothing runs between screenshots. A file is copied once, when all of these hold:
// - macOS marked it a screen capture (the `kMDItemIsScreenCapture` attribute it writes on each), so
//   other images saved or moved there are left alone;
// - it was made in the last `freshness` seconds, so an old screenshot moved back in isn't;
// - its image is complete (a PNG ends in its IEND chunk; other formats must decode).
// A file that isn't complete yet is looked at again on its next change, which the last write makes.
//
// The clipboard gets the file's bytes as they are, under the file's own type (PNG by default), and a
// TIFF of it made only if an app pasting asks for one.
@Observable
public final class ScreenshotClipboard {
    // The last screenshot copied: its name, when, and how long after the file was last written.
    public struct Copy: Equatable, Sendable {
        public let name: String
        public let at: Date
        public let delay: TimeInterval
    }

    public static let shared = ScreenshotClipboard()
    public static let key = "ScreenshotClipboard"

    public var enabled: Bool { Store.shared.bool(key: Self.key, defaultValue: false) }

    // What the settings show: the folder watched (nil when off), whether macmon may read it
    // (Documents and Desktop need the user's permission), and the last copy.
    public private(set) var folder: URL?
    public private(set) var readable = true
    public private(set) var lastCopy: Copy?

    private let fixedFolder: URL?
    private let pasteboard: NSPasteboard
    private let freshness: TimeInterval
    private let isScreenshot: (URL) -> Bool
    // Called after each copy (tests and the log).
    @ObservationIgnored public var onCopy: ((URL) -> Void)?

    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var copied: [String] = []
    @ObservationIgnored private var provider: TIFFProvider? // the pasteboard doesn't keep its item's provider alive
    @ObservationIgnored private var setting: SettingObserver?

    // `folder`: nil follows macOS's screenshot location setting.
    public init(folder: URL? = nil, pasteboard: NSPasteboard = .general, freshness: TimeInterval = 15,
                isScreenshot: @escaping (URL) -> Bool = ScreenshotClipboard.markedAsScreenCapture) {
        self.fixedFolder = folder
        self.pasteboard = pasteboard
        self.freshness = freshness
        self.isScreenshot = isScreenshot
    }

    isolated deinit { self.stop() }

    // Watches to match the setting from now on, including a change made outside the app
    // (`defaults write`, a declarative configuration).
    public func followSetting() {
        if self.setting == nil {
            self.setting = SettingObserver(key: Self.key) { ScreenshotClipboard.shared.update() }
        }
        self.update()
    }

    // Starts or stops watching to match the setting (or always, for a fixed folder).
    public func update() {
        if self.fixedFolder != nil || self.enabled { self.start() } else { self.stop() }
    }

    public func start() {
        let folder = (self.fixedFolder ?? Self.screenshotFolder()).standardizedFileURL.resolvingSymlinksInPath()
        if self.stream != nil && self.folder == folder { return }
        self.stop()
        // Lists the folder once now: for a protected folder (Documents, Desktop) this is when macOS
        // asks for access, rather than at the first screenshot.
        self.readable = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil

        var paths = [folder.path]
        if self.fixedFolder == nil { paths.append(Self.settingsFile.path) } // follows a new location
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, screenshotClipboardEvents, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0, flags) else {
            error("screenshot clipboard: can't watch \(folder.path)")
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            error("screenshot clipboard: can't watch \(folder.path)")
            return
        }
        self.stream = stream
        self.folder = folder
        info("screenshot clipboard: watching \(folder.path)")
    }

    public func stop() {
        guard let stream = self.stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        self.folder = nil
    }

    fileprivate func changed(_ paths: [String]) {
        guard let folder = self.folder else { return }
        for path in paths {
            if path == Self.settingsFile.path {
                if self.fixedFolder == nil { self.start() } // restarts only if the location moved
                continue
            }
            let url = URL(fileURLWithPath: path)
            guard url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
                  !url.lastPathComponent.hasPrefix("."), !self.copied.contains(path) else { continue }
            self.consider(url)
        }
    }

    private func consider(_ url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .isRegularFileKey, .contentTypeKey]),
              values.isRegularFile == true, let type = values.contentType, type.conforms(to: .image),
              let created = values.creationDate, Date().timeIntervalSince(created) < self.freshness,
              self.isScreenshot(url) else { return }
        guard let data = try? Data(contentsOf: url) else {
            if self.readable { error("screenshot clipboard: can't read \(url.lastPathComponent)") }
            self.readable = false
            return
        }
        self.readable = true
        guard Self.complete(data, type: type) else { return }

        self.copied.append(url.path)
        if self.copied.count > 32 { self.copied.removeFirst() }

        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        let provider = TIFFProvider(data: data)
        if type != .tiff { item.setDataProvider(provider, forTypes: [.tiff]) }
        self.pasteboard.clearContents()
        self.pasteboard.writeObjects([item])
        self.provider = provider
        let now = Date()
        self.lastCopy = Copy(name: url.lastPathComponent, at: now, delay: now.timeIntervalSince(values.contentModificationDate ?? now))
        debug("screenshot clipboard: copied \(url.lastPathComponent)")
        self.onCopy?(url)
    }

    // The whole image is there: a PNG ends with its IEND chunk; anything else decodes.
    nonisolated static func complete(_ data: Data, type: UTType) -> Bool {
        if type == .png {
            let iend: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
            return data.count > iend.count && data.suffix(iend.count).elementsEqual(iend)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetStatus(source) == .statusComplete && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    // macOS marks each screenshot it saves with this attribute.
    nonisolated public static func markedAsScreenCapture(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }

    nonisolated static var settingsFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/com.apple.screencapture.plist")
    }

    // Where macOS saves screenshots: System Settings' choice (Screenshot > Options), else the Desktop.
    nonisolated static func screenshotFolder() -> URL {
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String,
              !location.isEmpty else { return home.appendingPathComponent("Desktop") }
        return URL(fileURLWithPath: (location as NSString).expandingTildeInPath, isDirectory: true)
    }
}

// FSEvents calls this on the main queue (FSEventStreamSetDispatchQueue above).
nonisolated private func screenshotClipboardEvents(_ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
                                       _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
                                       _ ids: UnsafePointer<FSEventStreamEventId>) {
    guard let info, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
    let watcher = UInt(bitPattern: info) // the address only: the watcher itself is used on the main queue
    MainActor.assumeIsolated {
        Unmanaged<ScreenshotClipboard>.fromOpaque(UnsafeRawPointer(bitPattern: watcher)!).takeUnretainedValue().changed(paths)
    }
}

// Makes the TIFF only when an app pasting asks for it.
nonisolated private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider, Sendable {
    private let data: Data
    init(data: Data) { self.data = data }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = NSImage(data: self.data)?.tiffRepresentation else { return }
        item.setData(tiff, forType: .tiff)
    }
}

// Tells the main queue when a preference changes, in this process or another.
nonisolated private final class SettingObserver: NSObject, Sendable {
    private let key: String
    private let action: @MainActor @Sendable () -> Void

    init(key: String, action: @escaping @MainActor @Sendable () -> Void) {
        self.key = key
        self.action = action
        super.init()
        UserDefaults.standard.addObserver(self, forKeyPath: key, options: [], context: nil)
    }

    deinit { UserDefaults.standard.removeObserver(self, forKeyPath: self.key) }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        let action = self.action
        DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
    }
}
