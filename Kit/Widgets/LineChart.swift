//  Chart.swift

import Cocoa
import SwiftUI

public class LineChart: WidgetWrapper {
    private var labelState: Bool = false
    private var boxState: Bool = true
    private var frameState: Bool = false
    private var valueState: Bool = false
    private var valueColorState: Bool = false
    private var gradientFillState: Bool = true
    private var colorState: SColor = .systemAccent
    private var historyCount: Int = 60
    private var scaleState: Scale = .none
    
    private var chart: LineChartView = LineChartView(frame: NSRect(
        x: 0,
        y: 0,
        width: 32,
        height: Constants.Widget.height - (2*Constants.Widget.margin.y)
    ), num: 60, animation: false)
    private var colors: [SColor] = SColor.allCases.filter({ $0 != SColor.cluster })
    private var _value: Double = 0
    private var _pressureLevel: RAMPressure = .normal
    
    private var historyNumbers: [KeyValue_p] = [
        KeyValue_t(key: "30", value: "30"),
        KeyValue_t(key: "60", value: "60"),
        KeyValue_t(key: "90", value: "90"),
        KeyValue_t(key: "120", value: "120")
    ]
    private var width: CGFloat {
        get {
            switch self.historyCount {
            case 30:
                return 24
            case 60:
                return 32
            case 90:
                return 42
            case 120:
                return 52
            default:
                return 32
            }
        }
    }
    
    
    public var NSLabelCharts: [NSAttributedString] = []
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        var widgetTitle: String = title
        if config != nil {
            if let titleFromConfig = config!["Title"] as? String {
                widgetTitle = titleFromConfig
            }
            if let label = config!["Label"] as? Bool {
                self.labelState = label
            }
            if let box = config!["Box"] as? Bool {
                self.boxState = box
            }
            if let value = config!["Value"] as? Bool {
                self.valueState = value
            }
            if let unsupportedColors = config!["Unsupported colors"] as? [String] {
                self.colors = self.colors.filter{ !unsupportedColors.contains($0.key) }
            }
            if let color = config!["Color"] as? String {
                if let defaultColor = self.colors.first(where: { $0.key == color }) {
                    self.colorState = defaultColor
                }
            }
        }
        
        super.init(.lineChart, title: widgetTitle, frame: CGRect(
            x: Constants.Widget.margin.x,
            y: Constants.Widget.margin.y,
            width: 32 + (Constants.Widget.margin.x*2),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        
        self.canDrawConcurrently = true
        
        if !preview {
            self.boxState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_box", defaultValue: self.boxState)
            self.frameState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_frame", defaultValue: self.frameState)
            self.valueState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_value", defaultValue: self.valueState)
            self.labelState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_label", defaultValue: self.labelState)
            self.valueColorState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_valueColor", defaultValue: self.valueColorState)
            self.gradientFillState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_gradientFill", defaultValue: self.gradientFillState)
            self.colorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_color", defaultValue: self.colorState.key))
            self.historyCount = Store.shared.int(key: "\(self.title)_\(self.type.rawValue)_historyCount", defaultValue: self.historyCount)
            self.scaleState = Scale.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_scale", defaultValue: self.scaleState.key))
            
            self.chart.setScale(self.scaleState)
            self.chart.reinit(self.historyCount)
        }
        self.chart.setGradientFill(self.gradientFillState)
        
        if self.labelState {
            self.setFrameSize(NSSize(width: Constants.Widget.width + 6 + (Constants.Widget.margin.x*2), height: self.frame.size.height))
        }
        
        if preview {
            var list: [DoubleValue] = []
            for _ in 0..<16 {
                list.append(DoubleValue(Double.random(in: 0..<1)))
            }
            self.chart.setPoints(list)
            self._value = 0.38
        }
        
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let stringAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 7, weight: .regular),
            NSAttributedString.Key.foregroundColor: NSColor.textColor,
            NSAttributedString.Key.paragraphStyle: style
        ]
        
        for char in String(self.title.prefix(3)).uppercased().reversed() {
            let str = NSAttributedString.init(string: "\(char)", attributes: stringAttributes)
            self.NSLabelCharts.append(str)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        var value: Double = 0
        var pressureLevel: RAMPressure = .normal
        self.queue.sync {
            value = self._value
            pressureLevel = self._pressureLevel
        }
        
        var width = self.width + (Constants.Widget.margin.x*2)
        var x: CGFloat = 0
        let lineWidth = 1 / (NSScreen.main?.backingScaleFactor ?? 1)
        let offset = lineWidth / 2
        var boxSize: CGSize = CGSize(width: self.width - (Constants.Widget.margin.x*2), height: self.frame.size.height)
        
        var color: NSColor = .controlAccentColor
        switch self.colorState {
        case .systemAccent: color = .controlAccentColor
        case .utilization: color = value.usageColor()
        case .pressure: color = pressureLevel.pressureColor()
        case .monochrome:
            if self.boxState {
                color = (self.isDarkMode ? NSColor.black : NSColor.white)
            } else {
                color = (self.isDarkMode ? NSColor.white : NSColor.black)
            }
        default: color = self.colorState.additional as? NSColor ?? .controlAccentColor
        }
        
        if self.labelState {
            let letterHeight = self.frame.height / 3
            let letterWidth: CGFloat = 6.0
            
            var yMargin: CGFloat = 0
            for char in self.NSLabelCharts {
                let rect = CGRect(x: x, y: yMargin, width: letterWidth, height: letterHeight)
                char.draw(with: rect)
                yMargin += letterHeight
            }
            
            width += letterWidth + Constants.Widget.spacing
            x = letterWidth + Constants.Widget.spacing
        }
        
        if self.valueState {
            let style = NSMutableParagraphStyle()
            style.alignment = .right
            
            var valueColor = self.isDarkMode ? NSColor.white : NSColor.black
            if self.valueColorState {
                valueColor = color
            }
            
            let stringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 8, weight: .regular),
                NSAttributedString.Key.foregroundColor: valueColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
            
            let rect = CGRect(x: x+2, y: boxSize.height-7, width: boxSize.width - 2, height: 7)
            let str = NSAttributedString.init(string: "\(Int((value.rounded(toPlaces: 2)) * 100))%", attributes: stringAttributes)
            str.draw(with: rect)
            
            boxSize.height = offset == 0.5 ? 10 : 9
        }
        
        let box = NSBezierPath(roundedRect: NSRect(
            x: x+offset,
            y: offset,
            width: self.width - offset*2,
            height: boxSize.height - (offset*2)
        ), xRadius: 2, yRadius: 2)
        
        if self.boxState {
            (self.isDarkMode ? NSColor.white : NSColor.black).set()
            box.stroke()
            box.fill()
            self.chart.setTransparent(false)
        } else if self.frameState {
            self.chart.setTransparent(true)
        } else {
            self.chart.setTransparent(true)
        }
        
        context.saveGState()
        context.translateBy(x: x+offset+lineWidth, y: offset)
        
        let chartSize = NSSize(
            width: box.bounds.width - (offset*2+lineWidth),
            height: box.bounds.height - offset
        )
        self.chart.setColor(color)
        self.chart.setFrameSize(chartSize)
        self.chart.draw(NSRect(origin: .zero, size: chartSize))
        
        context.restoreGState()
        
        if self.boxState || self.frameState {
            (self.isDarkMode ? NSColor.white : NSColor.black).set()
            box.lineWidth = lineWidth
            box.stroke()
        }
        
        self.setWidth(width)
    }
    
    public func setValue(_ newValue: Double) {
        self.queue.sync {
            self._value = newValue
        }
        self.chart.addValue(newValue)
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setPressure(_ newPressureLevel: RAMPressure) {
        let updated = self.queue.sync { () -> Bool in
            guard self._pressureLevel != newPressureLevel else { return false }
            self._pressureLevel = newPressureLevel
            return true
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    // MARK: - Settings
    
    public override func settings() -> NSView {
        let key = "\(self.title)_\(self.type.rawValue)"
        return hostedSettings(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsToggle("Label", key: "\(key)_label", defaultValue: self.labelState) { [weak self] in
                    guard let self else { return }
                    self.labelState = Store.shared.bool(key: "\(key)_label", defaultValue: self.labelState)
                    self.display()
                }
                SettingsToggle("Value", key: "\(key)_value", defaultValue: self.valueState) { [weak self] in
                    guard let self else { return }
                    self.valueState = Store.shared.bool(key: "\(key)_value", defaultValue: self.valueState)
                    self.display()
                }
                SettingsExclusiveToggles("Box", firstKey: "\(key)_box", firstDefault: self.boxState,
                                         "Frame", secondKey: "\(key)_frame", secondDefault: self.frameState) { [weak self] in
                    guard let self else { return }
                    self.boxState = Store.shared.bool(key: "\(key)_box", defaultValue: self.boxState)
                    self.frameState = Store.shared.bool(key: "\(key)_frame", defaultValue: self.frameState)
                    self.display()
                }
                SettingsToggle("Gradient fill", key: "\(key)_gradientFill", defaultValue: self.gradientFillState) { [weak self] in
                    guard let self else { return }
                    self.gradientFillState = Store.shared.bool(key: "\(key)_gradientFill", defaultValue: self.gradientFillState)
                    self.chart.setGradientFill(self.gradientFillState)
                    self.display()
                }
                SettingsColorPicker("Color", key: "\(key)_color", defaultValue: self.colorState, options: self.colors) { [weak self] in
                    guard let self else { return }
                    self.colorState = SColor.fromString(Store.shared.string(key: "\(key)_color", defaultValue: self.colorState.key), defaultValue: self.colorState)
                    self.display()
                }
                SettingsToggle("Colorize value", key: "\(key)_valueColor", defaultValue: self.valueColorState) { [weak self] in
                    guard let self else { return }
                    self.valueColorState = Store.shared.bool(key: "\(key)_valueColor", defaultValue: self.valueColorState)
                    self.display()
                }
                SettingsIntPicker("Number of reads in the chart", key: "\(key)_historyCount", defaultValue: self.historyCount,
                                  options: .list(self.historyNumbers)) { [weak self] value in
                    guard let self else { return }
                    self.historyCount = value
                    self.chart.reinit(value)
                    self.display()
                }
                SettingsPicker("Scaling", key: "\(key)_scale", defaultValue: self.scaleState.key,
                               options: .list(Scale.allCases.filter { $0 != .fixed })) { [weak self] in
                    guard let self else { return }
                    let value = Scale.fromString(Store.shared.string(key: "\(key)_scale", defaultValue: self.scaleState.key))
                    self.scaleState = value
                    self.chart.setScale(value)
                    self.display()
                }
            }
        })
    }
}
