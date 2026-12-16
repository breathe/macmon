import Cocoa
import SwiftUI

// Shared SwiftUI building blocks for the settings window's module previews. Previews are wider
// than popups and fill the settings content area.

// MARK: - Hosting

// Hosts a SwiftUI preview in the settings window. The view exists only while the preview is shown
// (PreviewWrapper loads and unloads content); the module keeps feeding the model in between, so
// histories are ready when it opens again.
open class SwiftUIPreview: PreviewWrapper {
    private var host: NSHostingView<AnyView>?

    open func makeView() -> AnyView {
        AnyView(SwiftUI.EmptyView())
    }

    open override func loadContent() {
        let host = NSHostingView(rootView: AnyView(self.makeView().frame(maxWidth: .infinity, alignment: .topLeading)))
        host.sizingOptions = [.intrinsicContentSize]
        self.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.host = host
    }

    open override func unloadContent() {
        self.host?.removeFromSuperview()
        self.host = nil
    }
}

// MARK: - Layout

// A titled group on a rounded background.
public struct PreviewSection<Content: View>: View {
    private let title: String?
    private let subtitle: String?
    private let content: Content

    public init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = self.title {
                HStack {
                    Text(localizedString(title)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if let subtitle = self.subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                self.content
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// A labelled horizontal bar for a 0...1 value; `text` replaces the percentage shown on the right.
public struct PreviewBar: View {
    private let title: String
    private let value: Double?
    private let color: Color
    private let text: String?

    public init(_ title: String, value: Double?, color: Color = .accentColor, text: String? = nil) {
        self.title = title
        self.value = value
        self.color = color
        self.text = text
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(localizedString(self.title)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(self.text ?? self.value.map { PopupFormat.percent($0) } ?? "n/a").monospacedDigit()
            }
            .font(.system(size: 11))
            PreviewCapsule(value: self.value ?? 0, color: self.color)
        }
    }
}

// A thin capsule filled to `value` (0...1); several parts stack left to right.
public struct PreviewCapsule: View {
    private let parts: [(value: Double, color: Color)]
    private let height: CGFloat

    public init(value: Double, color: Color = .accentColor, height: CGFloat = 6) {
        self.parts = [(value, color)]
        self.height = height
    }

    public init(parts: [(value: Double, color: Color)], height: CGFloat = 6) {
        self.parts = parts
        self.height = height
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                HStack(spacing: 0) {
                    ForEach(Array(self.parts.enumerated()), id: \.offset) { _, part in
                        Rectangle().fill(part.color).frame(width: geometry.size.width * min(max(part.value, 0), 1))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: self.height)
    }
}

// A colored dot, a title and a value.
public struct PreviewLegendValue: View {
    private let color: Color
    private let title: String
    private let value: String

    public init(color: Color, title: String, value: String) {
        self.color = color
        self.title = title
        self.value = value
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle().fill(self.color).frame(width: 8, height: 8)
            Text(localizedString(self.title)).foregroundStyle(.secondary)
            Text(self.value).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

// A large usage ring for previews (the popup ring, scaled up).
public struct PreviewRing: View {
    private let value: Double
    private let segments: [(value: Double, color: Color)]
    private let label: String

    public init(value: Double, segments: [(value: Double, color: Color)] = [], label: String = "usage") {
        self.value = value
        self.segments = segments
        self.label = label
    }

    public var body: some View {
        UsageRing(value: self.value, segments: self.segments, label: self.label)
            .scaleEffect(1.8)
            .frame(width: 76, height: 76)
    }
}

// A status dot with "Connected"-style text.
public struct PreviewStatus: View {
    private let up: Bool?

    public init(_ up: Bool?) {
        self.up = up
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle().fill(self.up == true ? Color.green : self.up == false ? Color.red : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
            Text(self.up == true ? "Up" : self.up == false ? "Down" : "Unknown")
        }
    }
}

// MARK: - History

// Raw samples (any unit) for charts drawn relative to their peak in the window.
public struct RawHistory: Sendable {
    public struct Sample: Sendable {
        public let date: Date
        public let values: [Double?]
    }

    public private(set) var samples: [Sample] = []
    public let capacity: Int

    public init(capacity: Int = 600) {
        self.capacity = capacity
    }

    public mutating func append(_ values: [Double?], at date: Date = Date()) {
        self.samples.append(Sample(date: date, values: values))
        if self.samples.count > self.capacity {
            self.samples.removeFirst(self.samples.count - self.capacity)
        }
    }

    // The largest value of any series in the window.
    public var peak: Double {
        self.samples.reduce(0) { result, sample in max(result, sample.values.compactMap { $0 }.max() ?? 0) }
    }

    // Every series scaled to the shared peak, for PopupHistoryChart.
    public var scaled: HistoryBuffer {
        let peak = self.peak
        var buffer = HistoryBuffer(capacity: self.capacity)
        for sample in self.samples {
            buffer.append(sample.values.map { value in value.map { peak > 0 ? max($0, 0) / peak : 0 } }, at: sample.date)
        }
        return buffer
    }
}
