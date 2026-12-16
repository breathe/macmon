import Cocoa
import SwiftUI
import Kit

// MARK: - Model

@Observable
final class ClockPopupModel {
    var clocks: [Clock_t] = []
    var now = Date()
    var showCalendar: Bool
    var showWeekNumbers: Bool
    // First day of the month the calendar shows.
    var month: Date

    init(showCalendar: Bool, showWeekNumbers: Bool) {
        self.showCalendar = showCalendar
        self.showWeekNumbers = showWeekNumbers
        self.month = ClockPopupModel.startOfMonth(Date())
    }

    var visibleClocks: [Clock_t] {
        self.clocks.sorted(by: { $0.popupIndex < $1.popupIndex }).filter(\.popupState)
    }

    func showMonth(offset: Int) {
        self.month = Calendar.current.date(byAdding: .month, value: offset, to: self.month).map(ClockPopupModel.startOfMonth) ?? self.month
    }

    func showToday() {
        self.month = ClockPopupModel.startOfMonth(self.now)
    }

    static func startOfMonth(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    // Changes in these change the popup's height.
    var layoutSignature: [AnyHashable] {
        [self.visibleClocks.map(\.id), self.showCalendar, self.showWeekNumbers, CalendarGrid.weeks(for: self.month).count]
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: ClockPopupModel

    public override init(_ module: ModuleType) {
        self.model = ClockPopupModel(
            showCalendar: Store.shared.bool(key: "\(module.stringValue)_calendar", defaultValue: true),
            showWeekNumbers: Store.shared.bool(key: "\(module.stringValue)_calendarWeekNumbers", defaultValue: false)
        )
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(ClockPopupView(model: self.model))
    }

    public override func appear() {
        // Back to the current month each time the popup opens.
        self.changingLayout { self.model.showToday() }
    }

    internal func callback(_ list: [Clock_t]) {
        self.changingLayout {
            self.model.clocks = list
            self.model.now = list.first?.value ?? Date()
        }
    }

    private func changingLayout(_ update: () -> Void) {
        let before = self.model.layoutSignature
        update()
        if before != self.model.layoutSignature { self.contentSizeChanged() }
    }

    // MARK: Settings

    override func makeSettings() -> AnyView {
        AnyView(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsToggle("Calendar", key: "\(self.title)_calendar", defaultValue: true) { [weak self] in
                    guard let self else { return }
                    self.changingLayout { self.model.showCalendar = Store.shared.bool(key: "\(self.title)_calendar", defaultValue: true) }
                }
                SettingsToggle("Show week numbers", key: "\(self.title)_calendarWeekNumbers", defaultValue: false) { [weak self] in
                    guard let self else { return }
                    self.changingLayout { self.model.showWeekNumbers = Store.shared.bool(key: "\(self.title)_calendarWeekNumbers", defaultValue: false) }
                }
            }
            ClockOrderSettings(clocks: self.model.clocks) { [weak self] in
                guard let self else { return }
                self.changingLayout { self.model.clocks = self.model.clocks }
            }
        })
    }
}

// Which clocks the popup shows, and in what order.
private struct ClockOrderSettings: View {
    @State private var clocks: [Clock_t]
    let changed: () -> Void

    init(clocks: [Clock_t], changed: @escaping () -> Void) {
        self._clocks = State(initialValue: clocks.sorted { $0.popupIndex < $1.popupIndex })
        self.changed = changed
    }

    var body: some View {
        SettingsSection("Clocks in the popup") {
            ForEach(Array(self.clocks.enumerated()), id: \.element.id) { index, clock in
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(get: { clock.popupState }, set: { self.setVisible(index, $0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    Text(clock.name)
                    Spacer()
                    Button { self.move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain).disabled(index == 0)
                    Button { self.move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.plain).disabled(index == self.clocks.count - 1)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
            }
        }
    }

    private func setVisible(_ index: Int, _ visible: Bool) {
        self.clocks[index].popupState = visible
        self.changed()
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard self.clocks.indices.contains(target) else { return }
        self.clocks.swapAt(index, target)
        for i in self.clocks.indices { self.clocks[i].popupIndex = i }
        self.changed()
    }
}

// MARK: - View

struct ClockPopupView: View {
    let model: ClockPopupModel

    var body: some View {
        PopupContainer {
            if self.model.showCalendar {
                CalendarGrid(model: self.model)
            }
            if !self.model.visibleClocks.isEmpty {
                PopupSection("Clocks") {
                    VStack(spacing: 8) {
                        ForEach(self.model.visibleClocks, id: \.id) { clock in
                            ClockRow(clock: clock)
                        }
                    }
                }
            }
        }
    }
}

struct CalendarGrid: View {
    let model: ClockPopupModel

    private var calendar: Calendar { Calendar.current }

    private var weekdays: [String] {
        let symbols = self.calendar.veryShortStandaloneWeekdaySymbols
        let first = self.calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    // The month's weeks, each seven days long, including days from the neighbouring months.
    static func weeks(for month: Date) -> [[Date]] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let firstWeek = calendar.dateInterval(of: .weekOfMonth, for: interval.start) else { return [] }
        var weeks: [[Date]] = []
        var day = firstWeek.start
        while day < interval.end {
            var week: [Date] = []
            for _ in 0..<7 {
                week.append(day)
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? day
            }
            weeks.append(week)
        }
        return weeks
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(self.model.month.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                CalendarNavButton(symbol: "chevron.left") { self.model.showMonth(offset: -1) }
                CalendarNavButton(symbol: "circle.fill", size: 5) { self.model.showToday() }
                CalendarNavButton(symbol: "chevron.right") { self.model.showMonth(offset: 1) }
            }
            Grid(horizontalSpacing: 0, verticalSpacing: 2) {
                GridRow {
                    if self.model.showWeekNumbers {
                        Text("").frame(maxWidth: .infinity)
                    }
                    ForEach(Array(self.weekdays.enumerated()), id: \.offset) { _, symbol in
                        Text(symbol).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                .font(.system(size: 10, weight: .medium))
                ForEach(CalendarGrid.weeks(for: self.model.month), id: \.first) { week in
                    GridRow {
                        if self.model.showWeekNumbers {
                            Text("\(self.calendar.component(.weekOfYear, from: week[0]))")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(week, id: \.self) { day in
                            CalendarDay(day: day,
                                        inMonth: self.calendar.isDate(day, equalTo: self.model.month, toGranularity: .month),
                                        today: self.calendar.isDate(day, inSameDayAs: self.model.now))
                        }
                    }
                }
            }
        }
    }
}

private struct CalendarNavButton: View {
    let symbol: String
    var size: CGFloat = 10
    let action: () -> Void

    var body: some View {
        Button(action: self.action) {
            Image(systemName: self.symbol)
                .font(.system(size: self.size, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// A day: click copies its date, double-click opens Calendar.
private struct CalendarDay: View {
    let day: Date
    let inMonth: Bool
    let today: Bool

    var body: some View {
        Text("\(Calendar.current.component(.day, from: self.day))")
            .font(.system(size: 11, weight: self.today ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(self.today ? AnyShapeStyle(Color.white) : self.inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .frame(width: 22, height: 20)
            .background { if self.today { Circle().fill(Color.accentColor) } }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
                NSWorkspace.shared.open([], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            .onTapGesture {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(self.day.formatted(date: .numeric, time: .omitted), forType: .string)
            }
            .help(self.day.formatted(date: .complete, time: .omitted))
    }
}

struct ClockRow: View {
    let clock: Clock_t

    private var timeZone: TimeZone { TimeZone(from: self.clock.tz) }
    private var date: Date { self.clock.value ?? Date() }

    // "GMT+2 · Tue · +1" (weekday and day offset only for clocks in other zones).
    private var details: String {
        let seconds = self.timeZone.secondsFromGMT(for: self.date)
        let sign = seconds < 0 ? "-" : "+"
        let hours = abs(seconds) / 3600, minutes = abs(seconds) / 60 % 60
        var parts = [minutes == 0 ? "GMT\(sign)\(hours)" : String(format: "GMT\(sign)%d:%02d", hours, minutes)]
        if self.clock.tz != "local" {
            let diff = ClockRow.dayOffset(of: self.timeZone, at: self.date)
            let formatter = DateFormatter()
            formatter.timeZone = self.timeZone
            formatter.dateFormat = "EEE"
            parts.append(formatter.string(from: self.date))
            if diff != 0 { parts.append(diff > 0 ? "+\(diff)" : "\(diff)") }
        }
        return parts.joined(separator: " · ")
    }

    // How many calendar days the clock's date is ahead of (or behind) the local date.
    static func dayOffset(of timeZone: TimeZone, at date: Date, local: TimeZone = .current) -> Int {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func day(in zone: TimeZone) -> Date? {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return utc.date(from: calendar.dateComponents([.year, .month, .day], from: date))
        }
        guard let remote = day(in: timeZone), let here = day(in: local) else { return 0 }
        return utc.dateComponents([.day], from: here, to: remote).day ?? 0
    }

    var body: some View {
        HStack(spacing: 10) {
            AnalogClock(date: self.date, timeZone: self.timeZone)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(self.clock.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Text(self.clock.formatted()).font(.system(size: 14, weight: .medium)).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(self.details).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

private struct AnalogClock: View {
    let date: Date
    let timeZone: TimeZone

    var body: some View {
        Canvas { context, size in
            var calendar = Calendar.current
            calendar.timeZone = self.timeZone
            let parts = calendar.dateComponents([.hour, .minute, .second], from: self.date)
            let hour = Double(parts.hour ?? 0), minute = Double(parts.minute ?? 0), second = Double(parts.second ?? 0)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2

            context.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)), with: .style(.secondary), lineWidth: 1)
            func hand(_ fraction: Double, length: Double, width: CGFloat, style: GraphicsContext.Shading) {
                let angle = fraction * 2 * .pi - .pi / 2
                var path = Path()
                path.move(to: center)
                path.addLine(to: CGPoint(x: center.x + cos(angle) * radius * length, y: center.y + sin(angle) * radius * length))
                context.stroke(path, with: style, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            hand((hour.truncatingRemainder(dividingBy: 12) + minute / 60) / 12, length: 0.5, width: 2, style: .style(.primary))
            hand((minute + second / 60) / 60, length: 0.75, width: 1.5, style: .style(.primary))
            hand(second / 60, length: 0.8, width: 0.75, style: .color(.accentColor))
        }
    }
}
