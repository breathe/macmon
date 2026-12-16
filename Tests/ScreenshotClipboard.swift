import XCTest
import AppKit
import Kit

// A new screenshot reaches the clipboard, byte for byte and quickly; other images don't.
final class ScreenshotClipboardTests: XCTestCase {
    private var folder: URL!
    private var pasteboard: NSPasteboard!

    override func setUp() {
        self.folder = FileManager.default.temporaryDirectory.appendingPathComponent("macmon unit test (new screenshots are copied) \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        self.pasteboard = NSPasteboard(name: NSPasteboard.Name("macmon-test-\(UUID().uuidString)"))
    }

    override func tearDown() {
        self.pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: self.folder)
    }

    private func png() -> Data {
        let image = NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    // Written as screencapture does: a hidden file, marked, then renamed into place.
    private func save(_ data: Data, as name: String, screenshot: Bool = true, age: TimeInterval = 0) -> URL {
        let temp = self.folder.appendingPathComponent(".\(name)")
        try! data.write(to: temp)
        if screenshot {
            let value = try! PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
            _ = value.withUnsafeBytes { setxattr(temp.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, value.count, 0, 0) }
        }
        if age > 0 {
            try! FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-age)], ofItemAtPath: temp.path)
        }
        let url = self.folder.appendingPathComponent(name)
        try! FileManager.default.moveItem(at: temp, to: url)
        return url
    }

    private func watcher() -> ScreenshotClipboard {
        let watcher = ScreenshotClipboard(folder: self.folder, pasteboard: self.pasteboard)
        watcher.start()
        return watcher
    }

    func testCopiesANewScreenshotQuickly() {
        let watcher = self.watcher()
        defer { watcher.stop() }
        let copied = expectation(description: "copied")
        watcher.onCopy = { _ in copied.fulfill() }

        let data = self.png()
        let start = Date()
        _ = self.save(data, as: "Screenshot 1.png")
        wait(for: [copied], timeout: 2)
        let latency = Date().timeIntervalSince(start)
        print("screenshot clipboard latency: \(Int(latency * 1000)) ms")
        XCTAssertLessThan(latency, 0.5)

        XCTAssertEqual(self.pasteboard.data(forType: .png), data, "the file's own bytes")
        XCTAssertEqual(watcher.folder, self.folder.resolvingSymlinksInPath())
        XCTAssertTrue(watcher.readable)
        XCTAssertEqual(watcher.lastCopy?.name, "Screenshot 1.png")
        XCTAssertLessThan(watcher.lastCopy?.delay ?? 1, 0.5)
        XCTAssertNotNil(self.pasteboard.data(forType: .tiff).flatMap(NSImage.init(data:)), "a TIFF when asked for")
    }

    func testCopiesOnlyWhenComplete() {
        let watcher = self.watcher()
        defer { watcher.stop() }
        let copied = expectation(description: "copied")
        watcher.onCopy = { _ in copied.fulfill() }

        // Written in place in two parts: only the second makes a whole PNG.
        let data = self.png()
        let url = self.save(data.prefix(data.count / 2), as: "Screenshot 2.png")
        let handle = try! FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(data.suffix(from: data.count / 2))
        try! handle.close()

        wait(for: [copied], timeout: 2)
        XCTAssertEqual(self.pasteboard.data(forType: .png), data)
    }

    func testLeavesOtherImagesAlone() {
        let watcher = self.watcher()
        defer { watcher.stop() }
        let copied = expectation(description: "nothing copied")
        copied.isInverted = true
        watcher.onCopy = { _ in copied.fulfill() }

        _ = self.save(self.png(), as: "Not a screenshot.png", screenshot: false)
        _ = self.save(self.png(), as: "Screenshot old.png", age: 3_600)
        wait(for: [copied], timeout: 1)
        XCTAssertNil(self.pasteboard.data(forType: .png))
    }

    func testCopiesEachScreenshotOnce() {
        let watcher = self.watcher()
        defer { watcher.stop() }
        var count = 0
        watcher.onCopy = { _ in count += 1 }

        let url = self.save(self.png(), as: "Screenshot 3.png")
        let first = expectation(description: "copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { first.fulfill() }
        wait(for: [first], timeout: 2)
        // Something else is copied, then the screenshot's attributes change (Finder, Spotlight).
        self.pasteboard.clearContents()
        self.pasteboard.setString("mine", forType: .string)
        _ = setxattr(url.path, "com.apple.test", "x", 1, 0, 0)
        let later = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { later.fulfill() }
        wait(for: [later], timeout: 2)

        XCTAssertEqual(count, 1)
        XCTAssertEqual(self.pasteboard.string(forType: .string), "mine", "the user's copy is kept")
    }
}
