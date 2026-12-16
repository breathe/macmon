import XCTest
import Kit

// Renders widget settings views (SwiftUI on SettingsKit) for visual review.
final class WidgetSettingsTests: XCTestCase {
    @MainActor
    func testLineChartSettingsRender() throws {
        let widget = LineChart(title: "CPU", config: nil)
        try renderViewSnapshot(widget.settings(), width: 620, name: "widget-linechart-settings")
    }

    @MainActor
    func testSpeedSettingsRender() throws {
        let widget = SpeedWidget(title: "Network", config: nil)
        try renderViewSnapshot(widget.settings(), width: 620, name: "widget-speed-settings")
    }

    @MainActor
    func testStackSettingsRender() throws {
        let widget = StackWidget(title: "Sensors", config: nil)
        widget.setValues([Stack_t(key: "a", value: "48°", label: "CPU"), Stack_t(key: "b", value: "41°", label: "GPU")])
        let rendered = expectation(description: "values applied")
        DispatchQueue.main.async { rendered.fulfill() }
        wait(for: [rendered], timeout: 2)
        try renderViewSnapshot(widget.settings(), width: 620, name: "widget-stack-settings")
    }
}
