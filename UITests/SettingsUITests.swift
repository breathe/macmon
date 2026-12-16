import XCTest

// Drives the real app through accessibility. Each test launches macmon with `--ui-testing`, which
// gives it fresh preferences of its own and a throwaway database (the user's settings are never
// touched) and opens its windows on another screen when there is one. Settings controls are
// identified by the preference key they write. A setting counts as saved when, after relaunching
// on the same test preferences (`--keep-preferences`), the control shows the new value.
@MainActor
final class SettingsUITests: XCTestCase {
    private static let modules = ["CPU", "GPU", "RAM", "Disk", "Network", "Battery", "Sensors", "Bluetooth", "Clock"]

    private func launch(_ arguments: [String], keepPreferences: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--no-preview"] + (keepPreferences ? ["--keep-preferences"] : []) + arguments
        app.launch()
        self.addTeardownBlock { @MainActor in app.terminate() }
        return app
    }

    // Quits and relaunches on the same test preferences.
    private func relaunch(_ app: XCUIApplication, _ arguments: [String]) -> XCUIApplication {
        app.terminate()
        return self.launch(arguments, keepPreferences: true)
    }

    private func settingsWindow(_ app: XCUIApplication) -> XCUIElement {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), "settings window did not open")
        XCTAssertGreaterThan(window.frame.height, 300, "settings window squeezed to \(window.frame.size)")
        return window
    }

    private func element(_ window: XCUIElement, _ identifier: String) -> XCUIElement {
        window.descendants(matching: .any)[identifier].firstMatch
    }

    private func selectTab(_ window: XCUIElement, _ title: String) {
        let tab = self.element(window, "moduleTabs").radioButtons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "no \(title) tab")
        tab.click()
    }

    private func switchValue(_ element: XCUIElement) -> Bool {
        (element.value as? Int ?? Int(element.value as? String ?? "") ?? 0) == 1
    }

    // MARK: - Navigation

    func testSidebarOpensModulePage() throws {
        let window = self.settingsWindow(self.launch(["--open-settings", "Dashboard"]))
        XCTAssertTrue(window.staticTexts["Processor"].waitForExistence(timeout: 5), "dashboard page not shown")
        self.element(window, "sidebar_CPU").click()
        XCTAssertTrue(self.element(window, "moduleTabs").waitForExistence(timeout: 5), "CPU module page not shown")
        self.element(window, "sidebar_Dashboard").click()
        XCTAssertTrue(window.staticTexts["Processor"].waitForExistence(timeout: 5), "back to the dashboard failed")
    }

    func testEveryModulePageAndTab() throws {
        let window = self.settingsWindow(self.launch(["--open-settings", "Dashboard"]))
        var visited = 0
        for module in SettingsUITests.modules {
            let row = self.element(window, "sidebar_\(module)")
            guard row.waitForExistence(timeout: 2) else { continue } // not available on this Mac
            row.click()
            let tabs = self.element(window, "moduleTabs")
            XCTAssertTrue(tabs.waitForExistence(timeout: 5), "\(module): module tabs not shown")
            for title in ["Widgets", "Popup", "Notifications", "Module"] where tabs.radioButtons[title].exists {
                tabs.radioButtons[title].click()
                XCTAssertEqual(tabs.radioButtons[title].value as? Int, 1, "\(module): \(title) tab not selected")
            }
            XCTAssertGreaterThan(window.frame.height, 300, "\(module): window squeezed")
            visited += 1
        }
        XCTAssertGreaterThanOrEqual(visited, 5, "too few module pages reachable")
    }

    // MARK: - Settings are saved

    func testModulePickerIsSaved() throws {
        var app = self.launch(["--open-settings", "CPU"])
        var window = self.settingsWindow(app)
        let picker = self.element(window, "CPU_processes")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "number of processes picker not found")
        picker.click()
        window.menuItems["3"].firstMatch.click()
        XCTAssertEqual(picker.value as? String, "3")

        app = self.relaunch(app, ["--open-settings", "CPU"])
        window = self.settingsWindow(app)
        XCTAssertTrue(self.element(window, "CPU_processes").waitForExistence(timeout: 5))
        XCTAssertEqual(self.element(window, "CPU_processes").value as? String, "3", "picker value not saved")
    }

    func testNotificationThresholdIsSaved() throws {
        var app = self.launch(["--open-settings", "CPU"])
        var window = self.settingsWindow(app)
        self.selectTab(window, "Notifications")
        let toggle = self.element(window, "CPU_notifications_totalLoad_state")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "total load threshold switch not found")
        XCTAssertFalse(self.switchValue(toggle))
        toggle.click()
        XCTAssertTrue(self.switchValue(toggle), "switch did not turn on")

        app = self.relaunch(app, ["--open-settings", "CPU"])
        window = self.settingsWindow(app)
        self.selectTab(window, "Notifications")
        let saved = self.element(window, "CPU_notifications_totalLoad_state")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(self.switchValue(saved), "threshold switch not saved")
    }

    func testWidgetStripAddsWidget() throws {
        var app = self.launch(["--open-settings", "CPU"])
        var window = self.settingsWindow(app)
        let widget = self.element(window, "widget_line_chart")
        XCTAssertTrue(widget.waitForExistence(timeout: 5), "line chart widget not in the strip")
        XCTAssertEqual(widget.value as? String, "off")
        widget.click()
        XCTAssertEqual(self.element(window, "widget_line_chart").value as? String, "on", "widget not added")

        app = self.relaunch(app, ["--open-settings", "CPU"])
        window = self.settingsWindow(app)
        let saved = self.element(window, "widget_line_chart")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.value as? String, "on", "added widget not saved")
        saved.click()
        XCTAssertEqual(self.element(window, "widget_line_chart").value as? String, "off", "widget not removed")
    }

    func testAppSettingsToggleIsSaved() throws {
        var app = self.launch(["--open-settings", "Settings"])
        var window = self.settingsWindow(app)
        let toggle = self.element(window, "keep_menubar_positions")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "keep menu bar positions switch not found")
        toggle.click()
        XCTAssertTrue(self.switchValue(toggle))

        app = self.relaunch(app, ["--open-settings", "Settings"])
        window = self.settingsWindow(app)
        let saved = self.element(window, "keep_menubar_positions")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(self.switchValue(saved), "app setting not saved")
    }

    // MARK: - Setup

    func testSetupPresetAndNavigation() throws {
        var app = self.launch(["--show-setup"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), "setup window did not open")
        XCTAssertTrue(window.staticTexts["Welcome to macmon"].exists)
        window.buttons["setup_next"].click()
        let basic = window.buttons["preset_Basic"]
        XCTAssertTrue(basic.waitForExistence(timeout: 5), "preset page not shown")
        basic.click()
        window.buttons["setup_previous"].click()
        XCTAssertTrue(window.staticTexts["Welcome to macmon"].waitForExistence(timeout: 5), "Previous did not go back")

        // Basic turns GPU off: its module page then shows it disabled.
        app = self.relaunch(app, ["--open-settings", "GPU"])
        let settings = self.settingsWindow(app)
        XCTAssertTrue(self.element(settings, "moduleTabs").waitForExistence(timeout: 5))
        let enabled = settings.toolbars.descendants(matching: .any).matching(NSPredicate(format: "value == 0 OR value == '0'")).firstMatch
        XCTAssertTrue(enabled.exists, "GPU should be disabled after choosing the Basic preset")
    }
}
