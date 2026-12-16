import XCTest
import Kit
@testable import Clock

final class ClockPopupTests: XCTestCase {
    func testCalendarWeeksCoverTheMonth() {
        let calendar = Calendar.current
        let month = calendar.date(from: DateComponents(year: 2026, month: 2, day: 1))!
        let weeks = CalendarGrid.weeks(for: month)
        XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
        let days = weeks.flatMap { $0 }.filter { calendar.isDate($0, equalTo: month, toGranularity: .month) }
        XCTAssertEqual(days.count, 28)
        XCTAssertTrue((4...6).contains(weeks.count))
    }

    @MainActor
    func testPopupRenders() throws {
        let model = ClockPopupModel(showCalendar: true, showWeekNumbers: true)
        let now = Date()
        model.now = now
        model.clocks = [
            Clock_t(id: "local", name: "Local time", format: "HH:mm:ss", tz: "local", value: now),
            Clock_t(id: "tokyo", name: "Tokyo", format: "HH:mm", tz: "Asia/Tokyo", value: now)
        ]
        try renderSnapshot(ClockPopupView(model: model), name: "clock-popup")
    }

    func testDayOffset() {
        // 2026-11-24 20:47 in Los Angeles is 2026-11-25 13:47 in Tokyo.
        let date = ISO8601DateFormatter().date(from: "2026-11-25T04:47:00Z")!
        let la = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(ClockRow.dayOffset(of: TimeZone(identifier: "Asia/Tokyo")!, at: date, local: la), 1)
        XCTAssertEqual(ClockRow.dayOffset(of: la, at: date, local: TimeZone(identifier: "Asia/Tokyo")!), -1)
        XCTAssertEqual(ClockRow.dayOffset(of: TimeZone(identifier: "America/Denver")!, at: date, local: la), 0)
    }
    
    @MainActor
    func testSettingsRender() throws {
        let settings = Settings(.clock)
        settings.load(widgets: [.stack])
        try renderViewSnapshot(settings, width: 620, name: "clock-settings")
    }
}
