import Cocoa
import SwiftUI
import Charts

public protocol Portal_p: NSView {
    var name: String { get }
    var height: CGFloat { get }
}

open class PortalWrapper: NSStackView, Portal_p {
    public var name: String
    public var height: CGFloat
    
    private let header: PortalHeader
    public let body: NSStackView
    
    public init(_ type: ModuleType, height: CGFloat = 100) {
        self.name = type.stringValue
        self.height = 20 + Constants.Popup.spacing + height
        
        self.header = PortalHeader(type.stringValue)
        self.body = {
            let view = NSStackView()
            
            view.orientation = .horizontal
            view.distribution = .fillEqually
            
            view.spacing = Constants.Popup.spacing*2
            view.edgeInsets = NSEdgeInsets(
                top: Constants.Popup.spacing,
                left: Constants.Popup.spacing,
                bottom: Constants.Popup.spacing,
                right: Constants.Popup.spacing
            )
            
            return view
        }()
        
        super.init(frame: .zero)
        
        self.orientation = .vertical
        self.alignment = .width
        self.spacing = Constants.Popup.spacing
        
        self.addArrangedSubview(self.header)
        self.addArrangedSubview(self.body)
        
        self.load()
        
        if self.body.subviews.isEmpty {
            self.body.addArrangedSubview(NSView())
        }
        
        self.heightAnchor.constraint(equalToConstant: self.height).isActive = true
        self.header.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.body.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
        self.body.bottomAnchor.constraint(equalTo: self.bottomAnchor).isActive = true
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    open func load() {
        self.body.addArrangedSubview(NSView())
    }
}

public class PortalHeader: NSStackView {
    private let name: String
    
    public init(_ name: String) {
        self.name = name
        
        super.init(frame: NSRect.zero)
        self.heightAnchor.constraint(equalToConstant: 20).isActive = true
        
        let title = NSTextField()
        title.isEditable = false
        title.isSelectable = false
        title.isBezeled = false
        title.wantsLayer = true
        title.textColor = .textColor
        title.backgroundColor = .clear
        title.canDrawSubviewsIntoLayer = true
        title.alignment = .natural
        title.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        title.stringValue = localizedString(name)
        
        let settings = NSButton()
        settings.heightAnchor.constraint(equalToConstant: 18).isActive = true
        settings.bezelStyle = .regularSquare
        settings.translatesAutoresizingMaskIntoConstraints = false
        settings.imageScaling = .scaleProportionallyDown
        settings.image = iconFromSymbol(name: "gearshape.fill", scale: .medium)
        settings.contentTintColor = .lightGray
        settings.isBordered = false
        settings.action = #selector(self.openSettings)
        settings.target = self
        settings.toolTip = localizedString("Open module settings")
        settings.focusRingType = .none
        
        self.addArrangedSubview(title)
        self.addArrangedSubview(NSView())
        self.addArrangedSubview(settings)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func openSettings() {
        self.window?.setIsVisible(false)
        NotificationCenter.default.post(name: .toggleSettings, object: nil, userInfo: ["module": self.name])
    }
}

// MARK: - SwiftUI tiles

// Hosts a SwiftUI dashboard tile in the body under the header. Subclasses provide the view.
open class SwiftUIPortal: PortalWrapper {
    open override func load() {
        self.body.orientation = .vertical
        self.body.distribution = .fill
        let host = NSHostingView(rootView: self.makeView())
        host.sizingOptions = []
        self.body.addArrangedSubview(host)
    }

    open func makeView() -> AnyView {
        AnyView(SwiftUI.EmptyView())
    }
}

// A small rate chart for tiles: two series, scaled to the larger one's peak, no axes or legend.
public struct PortalRateChart: View {
    private let samples: [(date: Date, first: Double, second: Double)]
    private let firstColor: Color
    private let secondColor: Color

    public init(_ samples: [(date: Date, first: Double, second: Double)], first: Color, second: Color) {
        self.samples = samples
        self.firstColor = first
        self.secondColor = second
    }

    public var body: some View {
        let peak = max(self.samples.map { max($0.first, $0.second) }.max() ?? 0, 1)
        Chart {
            ForEach(Array(self.samples.enumerated()), id: \.offset) { _, sample in
                AreaMark(x: .value("Time", sample.date), y: .value("Value", sample.first / peak), series: .value("Series", "first"))
                    .foregroundStyle(self.firstColor.opacity(0.25))
                LineMark(x: .value("Time", sample.date), y: .value("Value", sample.first / peak), series: .value("Series", "first"))
                    .foregroundStyle(self.firstColor)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                LineMark(x: .value("Time", sample.date), y: .value("Value", sample.second / peak), series: .value("Series", "second"))
                    .foregroundStyle(self.secondColor)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .padding(4)
        .background(RoundedRectangle(cornerRadius: Constants.Popup.radius).fill(.quinary))
    }
}

// A labelled value with a colored dot (e.g. read/write).
public struct PortalColorRow: View {
    private let color: Color
    private let title: String
    private let value: String

    public init(color: Color, _ title: String, _ value: String) {
        self.color = color
        self.title = title
        self.value = value
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle().fill(self.color).frame(width: 7, height: 7)
            Text(localizedString(self.title)).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(self.value).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 11))
    }
}

// A ring for tiles, larger than the popup's.
public struct PortalRing: View {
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
            .scaleEffect(1.4)
            .frame(width: 58, height: 58)
            .frame(maxWidth: .infinity)
    }
}

// A stored color for tiles (an SColor key, with a fallback).
@MainActor
public func portalColor(_ key: String, _ fallback: SColor) -> Color {
    let color = SColor.fromString(Store.shared.string(key: key, defaultValue: fallback.key))
    return Color(nsColor: color.additional as? NSColor ?? fallback.additional as? NSColor ?? .systemGray)
}
