import XCTest
import Kit
@testable import macmon

final class AppSettingsTests: XCTestCase {
    @MainActor
    func testRenders() throws {
        let view = ApplicationSettings()
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 1400)
        try renderViewSnapshot(view, width: 620, name: "app-settings")
    }
}

final class DashboardTests: XCTestCase {
    @MainActor
    func testRenders() throws {
        let view = Dashboard()
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 900)
        try renderViewSnapshot(view, width: 620, name: "dashboard")
    }
}

final class SetupTests: XCTestCase {
    @MainActor
    func testRenders() throws {
        let window = SetupWindow()
        let view = try XCTUnwrap(window.contentView)
        try renderViewSnapshot(view, width: 700, name: "setup")
    }
}

final class SettingsWindowTests: XCTestCase {
    @MainActor
    func testRenders() throws {
        let window = SettingsWindow()
        // The window must keep a usable size on its own (it was once squeezed by hosted SwiftUI views).
        for page in ["Dashboard", "CPU", "Settings"] {
            NotificationCenter.default.post(name: .openModuleSettings, object: nil, userInfo: ["module": page])
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(window.frame.height, window.minSize.height, "\(page): window squeezed to \(window.frame.size)")
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 620), display: false)
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("settings-window.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        print("snapshot: \(url.path)")
        
        // The sidebar list is an outline/table view underneath: Dashboard plus each available module.
        func tables(_ view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
        }
        let rows = tables(view).map(\.numberOfRows).max() ?? 0
        let available = modules.filter(\.available).count
        print("sidebar rows: \(rows), available modules: \(available)")
        XCTAssertGreaterThanOrEqual(rows, available + 1)
    }
}

final class ModulePageTests: XCTestCase {
    @MainActor
    func testRenders() throws {
        let window = SettingsWindow()
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 700), display: false)
        NotificationCenter.default.post(name: .openModuleSettings, object: nil, userInfo: ["module": "CPU"])
        NotificationCenter.default.post(name: .togglePreview, object: nil, userInfo: ["module": "CPU"])
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("module-page.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        NotificationCenter.default.post(name: .togglePreview, object: nil, userInfo: ["module": "CPU"])
    }
}
