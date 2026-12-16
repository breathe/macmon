import Cocoa
import SwiftUI
import Charts

// Shared SwiftUI building blocks for module popups, so every popup looks and behaves the same.

// MARK: - History

// A capped, time-ordered list of samples for history charts. Each sample holds one value per
// series, normalized to 0...1 (nil = no value for that series at that time).
public struct HistoryBuffer: Sendable {
    public struct Sample: Identifiable, Sendable {
        public let id: Int
        public let date: Date
        public let values: [Double?]
    }

    public private(set) var samples: [Sample] = []
    public let capacity: Int
    private var nextID = 0

    public init(capacity: Int = 120) {
        self.capacity = capacity
    }

    public mutating func append(_ values: [Double?], at date: Date = Date()) {
        self.samples.append(Sample(id: self.nextID, date: date, values: values))
        self.nextID += 1
        if self.samples.count > self.capacity {
            self.samples.removeFirst(self.samples.count - self.capacity)
        }
    }
}

public struct HistorySeries: Sendable {
    public let name: String
    public let color: Color
    public let dashed: Bool
    public let filled: Bool

    public init(_ name: String, color: Color, dashed: Bool = false, filled: Bool = false) {
        self.name = name
        self.color = color
        self.dashed = dashed
        self.filled = filled
    }
}

// MARK: - Layout

public struct PopupContainer<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            self.content
        }
        .padding(Constants.Popup.margins + 2)
        .frame(width: Constants.Popup.width, alignment: .leading)
    }
}

public struct PopupSection<Content: View>: View {
    private let title: String
    private let content: Content

    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(self.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Divider()
            self.content
        }
    }
}

public struct PopupSubtitle: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(self.text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
    }
}

// A headline number with a caption underneath; put three in an HStack.
public struct PopupStat<Value: View>: View {
    private let caption: String
    private let value: Value

    public init(caption: String, @ViewBuilder value: () -> Value) {
        self.caption = caption
        self.value = value()
    }

    public init(_ text: String, caption: String) where Value == Text {
        self.caption = caption
        self.value = Text(text)
    }

    public var body: some View {
        VStack(spacing: 2) {
            self.value
                .font(.system(size: 18, weight: .medium))
                .monospacedDigit()
                .frame(height: 40)
            Text(self.caption)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

public struct PopupDetailRow: View {
    private let title: String
    private let value: String

    public init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    public var body: some View {
        HStack {
            Text(self.title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(self.value).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 11))
    }
}

// MARK: - Charts

// A ring showing 0...1. With segments, the ring is split into stacked colored parts (e.g. system
// and user load) that add up to the total.
public struct UsageRing: View {
    private let value: Double
    private let segments: [(value: Double, color: Color)]
    private let label: String

    public init(value: Double, segments: [(value: Double, color: Color)] = [], label: String = "usage") {
        self.value = min(max(value, 0), 1)
        self.segments = segments
        self.label = label
    }

    public var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 5)
            if self.segments.isEmpty {
                UsageRing.arc(from: 0, to: self.value, color: .accentColor)
            } else {
                ForEach(Array(UsageRing.stacked(self.segments).enumerated()), id: \.offset) { _, part in
                    UsageRing.arc(from: part.start, to: part.end, color: part.color)
                }
            }
            Text("\(Int((self.value * 100).rounded()))%")
                .font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
        .frame(width: 40, height: 40)
        .accessibilityElement()
        .accessibilityLabel(self.label)
        .accessibilityValue("\(Int((self.value * 100).rounded())) percent")
    }

    private static func arc(from start: Double, to end: Double, color: Color) -> some View {
        Circle()
            .trim(from: start, to: max(start, end))
            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .butt))
            .rotationEffect(.degrees(-90))
    }

    private static func stacked(_ segments: [(value: Double, color: Color)]) -> [(start: Double, end: Double, color: Color)] {
        var start = 0.0
        return segments.map { segment in
            let end = min(start + max(segment.value, 0), 1)
            defer { start = end }
            return (start, end, segment.color)
        }
    }
}

// Several series over time on a 0...100% scale, with a legend.
public struct PopupHistoryChart: View {
    private let samples: [HistoryBuffer.Sample]
    private let series: [HistorySeries]
    private let legend: [String]?
    private let note: String?
    private let percentAxis: Bool
    private let height: CGFloat

    // `legend` overrides the series names in the legend (e.g. to add a peak value); `note` is shown
    // at the end of the legend row (e.g. the scale shared by all series). Pass `percentAxis: false`
    // for values scaled to their own peak (rates), where percent labels would mean nothing.
    public init(_ history: HistoryBuffer, series: [HistorySeries], legend: [String]? = nil, note: String? = nil, percentAxis: Bool = true, height: CGFloat = 70) {
        self.samples = history.samples
        self.series = series
        self.legend = legend
        self.note = note
        self.percentAxis = percentAxis
        self.height = height
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Chart {
                ForEach(self.samples) { sample in
                    ForEach(Array(self.series.enumerated()), id: \.offset) { index, series in
                        if index < sample.values.count, let value = sample.values[index] {
                            if series.filled {
                                AreaMark(x: .value("Time", sample.date), y: .value(series.name, value * 100), series: .value("Series", series.name))
                                    .foregroundStyle(series.color.opacity(0.18))
                            }
                            LineMark(x: .value("Time", sample.date), y: .value(series.name, value * 100), series: .value("Series", series.name))
                                .foregroundStyle(series.color)
                                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: series.dashed ? [3, 2] : []))
                        }
                    }
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine()
                    if self.percentAxis {
                        AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%").font(.system(size: 9)) }
                    }
                }
            }
            .frame(height: self.height)

            HStack(spacing: 10) {
                ForEach(Array(self.series.enumerated()), id: \.offset) { index, series in
                    PopupLegend(color: series.color, dashed: series.dashed, label: self.legend?[safe: index] ?? series.name)
                }
                if let note = self.note {
                    Spacer(minLength: 4)
                    Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

public struct PopupLegend: View {
    private let color: Color
    private let dashed: Bool
    private let label: String

    public init(color: Color, dashed: Bool = false, label: String) {
        self.color = color
        self.dashed = dashed
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 4) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 3))
                path.addLine(to: CGPoint(x: 12, y: 3))
            }
            .stroke(self.color, style: StrokeStyle(lineWidth: 1.5, dash: self.dashed ? [3, 2] : []))
            .frame(width: 12, height: 6)
            Text(self.label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Processes

// Fixed-height list of top processes (empty slots keep the popup height stable). Right-click an app
// to quit it.
public struct PopupProcessList<P: Process_p>: View {
    private let processes: [P]
    private let slots: Int
    private let value: (P) -> String
    private let secondary: (P) -> String?

    public init(_ processes: [P], slots: Int, value: @escaping (P) -> String, secondary: @escaping (P) -> String? = { _ in nil }) {
        self.processes = processes
        self.slots = slots
        self.value = value
        self.secondary = secondary
    }

    public var body: some View {
        VStack(spacing: 2) {
            ForEach(0..<self.slots, id: \.self) { index in
                if self.processes.indices.contains(index) {
                    PopupProcessRow(process: self.processes[index], value: self.value(self.processes[index]), secondary: self.secondary(self.processes[index]))
                } else {
                    Color.clear.frame(height: 18)
                }
            }
        }
    }
}

private struct PopupProcessRow<P: Process_p>: View {
    let process: P
    let value: String
    let secondary: String?

    private var app: NSRunningApplication? {
        NSRunningApplication(processIdentifier: pid_t(self.process.pid))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: self.process.icon)
                .resizable()
                .frame(width: 14, height: 14)
            Text(self.app?.localizedName ?? self.process.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if let secondary = self.secondary {
                Text(secondary).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(self.value)
                .monospacedDigit()
                .frame(minWidth: 42, alignment: .trailing)
        }
        .font(.system(size: 11))
        .frame(height: 18)
        .contextMenu {
            if let app = self.app {
                Button("Quit \(app.localizedName ?? self.process.name)") { app.terminate() }
                Button("Force Quit") { app.forceTerminate() }
            }
        }
    }
}

// MARK: - Hosting

// Hosts a SwiftUI popup inside the existing popup window machinery. Subclasses provide the view.
open class SwiftUIPopup: PopupWrapper {
    public init(_ module: ModuleType) {
        super.init(module, frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: 0))
        self.orientation = .vertical
        self.distribution = .fill
        self.spacing = 0
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    open func makeView() -> AnyView {
        AnyView(SwiftUI.EmptyView())
    }

    public override func loadContent() {
        let host = NSHostingView(rootView: self.makeView())
        host.sizingOptions = [.intrinsicContentSize]
        self.addSection(host)
        self.resizeToFitContent()
    }

    // Call when the content's height may have changed (e.g. the number of process rows).
    public func contentSizeChanged() {
        guard self.contentLoaded else { return }
        DispatchQueue.main.async {
            self.layoutSubtreeIfNeeded()
            self.resizeToFitContent()
        }
    }

    // The popup's settings tab: the keyboard shortcut, then whatever the module adds.
    open override func settings() -> NSView? {
        hostedSettings(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsShortcut(value: self.keyboardShortcut) { [weak self] in self?.setKeyboardShortcut($0) }
            }
            self.makeSettings()
        })
    }

    // Extra sections for the popup's settings tab.
    open func makeSettings() -> AnyView {
        AnyView(SwiftUI.EmptyView())
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        self.indices.contains(index) ? self[index] : nil
    }
}

// Formatting shared by popups.
public enum PopupFormat {
    public static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    public static func bytes(_ value: Double) -> String {
        Units(bytes: Int64(value)).getReadableMemory(style: .memory)
    }

    public static func thermal(_ rawValue: Int?) -> String {
        let states = ["Nominal", "Fair", "Serious", "Critical"]
        return rawValue.flatMap { states.indices.contains($0) ? states[$0] : nil } ?? "Unknown"
    }
}
