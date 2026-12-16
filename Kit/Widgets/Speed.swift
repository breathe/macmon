import Cocoa
import SwiftUI

public class SpeedWidget: WidgetWrapper {
    private var icon: String = "none" // fork: no activity dots by default; the rates say the same
    private var valueState: Bool = true
    private var unitsState: Bool = true
    private var monochromeState: Bool = false
    private var valueColorState: String = "none"
    private var iconColorState: String = "default"
    private var valueAlignmentState: String = "right"
    private var modeState: String = "twoRows"
    private var iconAlignmentState: String = "left"
    private var displayValueState: String = "oi"
    
    private var inputColorState: SColor = .secondBlue
    private var outputColorState: SColor = .secondRed
    
    private var symbols: (input: String, output: String) = ("I", "O")
    private var words: (input: String, output: String) = ("Input", "Output")
    
    private var _inputValue: Int64 = 0
    private var _outputValue: Int64 = 0
    private var inputValue: Int64 {
        get { self.queue.sync { self._inputValue } }
        set { self.queue.sync { self._inputValue = newValue } }
    }
    private var outputValue: Int64 {
        get { self.queue.sync { self._outputValue } }
        set { self.queue.sync { self._outputValue = newValue } }
    }
    
    private var width: CGFloat = 58
    
    
    private var inputColor: (String) -> NSColor {{ state in
        if state == "none" { return .textColor }
        var color = self.monochromeState ? MonochromeColor.blue : (self.inputColorState.additional as? NSColor ?? NSColor.systemBlue)
        if self.inputValue < 1024 {
            if state == "transparent" {
                color = .clear
            } else if state == "default" {
                color = .textColor
            }
        }
        return color
    }}
    private var outputColor: (String) -> NSColor {{ state in
        if state == "none" { return .textColor }
        var color = self.monochromeState ? MonochromeColor.red : (self.outputColorState.additional as? NSColor ?? NSColor.red)
        if self.outputValue < 1024 {
            if state == "transparent" {
                color = .clear
            } else if state == "default" {
                color = .textColor
            }
        }
        return color
    }}
    
    private var valueAlignment: NSTextAlignment {
        get {
            if let alignmentPair = Alignments.first(where: { $0.key == self.valueAlignmentState }) {
                return alignmentPair.additional as? NSTextAlignment ?? .left
            }
            return .left
        }
    }
    
    private var base: DataSizeBase {
        DataSizeBase(rawValue: Store.shared.string(key: "\(self.title)_base", defaultValue: "byte")) ?? .byte
    }
    private var speedUnit: String {
        networkSpeedUnit(from: Store.shared.string(key: "\(self.title)_speedUnit", defaultValue: NetworkSpeedUnitAuto)).key
    }
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        let widgetTitle: String = title
        if config != nil {
            if let symbols = config!["Symbols"] as? NSDictionary {
                if let i = symbols["Input"] as? String { self.symbols.input = i }
                if let o = symbols["Output"] as? String { self.symbols.output = o }
            }
            if let icon = config!["Icon"] as? String { self.icon = icon }
            if let words = config!["Words"] as? NSDictionary {
                if let i = words["Input"] as? String { self.words.input = i }
                if let o = words["Output"] as? String { self.words.output = o }
            }
        }
        
        super.init(.speed, title: widgetTitle, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: self.width,
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        self.canDrawConcurrently = true
        
        if !preview {
            self.valueState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_value", defaultValue: self.valueState)
            self.icon = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_icon", defaultValue: self.icon)
            self.unitsState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_units", defaultValue: self.unitsState)
            self.monochromeState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_monochrome", defaultValue: self.monochromeState)
            self.valueColorState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_valueColor", defaultValue: self.valueColorState)
            if self.valueColorState == "0" {
                self.valueColorState = "none"
            }
            self.inputColorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_downloadColor", defaultValue: self.inputColorState.key))
            self.outputColorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_uploadColor", defaultValue: self.outputColorState.key))
            self.valueAlignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_valueAlignment", defaultValue: self.valueAlignmentState)
            self.modeState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_mode", defaultValue: self.modeState)
            self.iconAlignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_iconAlignment", defaultValue: self.iconAlignmentState)
            self.iconColorState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_iconColor", defaultValue: self.iconColorState)
            self.displayValueState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_displayValue", defaultValue: self.displayValueState)
        }
        
        if preview {
            self.inputValue = 8947141
            self.outputValue = 478678
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        var width: CGFloat = 0
        switch self.modeState {
        case "oneRow":
            width = self.drawOneRow()
        case "twoRows":
            width = self.drawTwoRows()
        default:
            width = 0
        }
        
        self.setWidth(width)
    }
    
    // MARK: - one row
    
    private func drawOneRow() -> CGFloat {
        var width: CGFloat = Constants.Widget.margin.x
        
        if self.displayValueState.first == "i" {
            width = self.drawRowItem(
                initWidth: width,
                symbol: self.symbols.input,
                iconColor: self.inputColor(self.iconColorState),
                value: self.inputValue,
                valueColor: self.inputColor(self.valueColorState)
            )
        } else {
            width = self.drawRowItem(
                initWidth: width,
                symbol: self.symbols.output,
                iconColor: self.outputColor(self.iconColorState),
                value: self.outputValue,
                valueColor: self.outputColor(self.valueColorState)
            )
        }
        
        if self.displayValueState.count > 1 {
            width += Constants.Widget.spacing*3
            if self.displayValueState.last == "i" {
                width = self.drawRowItem(
                    initWidth: width,
                    symbol: self.symbols.input,
                    iconColor: self.inputColor(self.iconColorState),
                    value: self.inputValue,
                    valueColor: self.inputColor(self.valueColorState)
                )
            } else {
                width = self.drawRowItem(
                    initWidth: width,
                    symbol: self.symbols.output,
                    iconColor: self.outputColor(self.iconColorState),
                    value: self.outputValue,
                    valueColor: self.outputColor(self.valueColorState)
                )
            }
        }
        
        return width + Constants.Widget.margin.x
    }
    
    private func drawRowItem(initWidth: CGFloat, symbol: String, iconColor: NSColor, value: Int64, valueColor: NSColor) -> CGFloat {
        var width = initWidth
        
        if self.iconAlignmentState == "left" {
            switch self.icon {
            case "dots":
                width += self.drawDot(CGPoint(x: width, y: 0), color: iconColor)
            case "arrows":
                width += self.drawArrow(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            case "chars":
                width += self.drawChar(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            default: break
            }
            width += self.valueState && self.icon != "none" ? 2 : 0
        }
        
        if self.valueState {
            width += self.drawValue(value, offset: CGPoint(x: width, y: 0), color: valueColor)
        }
        
        if self.iconAlignmentState == "right" {
            if self.valueState {
                width += 2
            }
            switch self.icon {
            case "dots":
                width += self.drawDot(CGPoint(x: width, y: 0), color: iconColor)
            case "arrows":
                width += self.drawArrow(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            case "chars":
                width += self.drawChar(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            default: break
            }
        }
        
        return width
    }
    
    private func drawValue(_ value: Int64, offset: CGPoint, color: NSColor) -> CGFloat {
        var rowWidth: CGFloat = self.unitsState ? 58 : 32
        let height: CGFloat = self.frame.height
        let style = NSMutableParagraphStyle()
        style.alignment = self.valueAlignment
        let size: CGFloat = 10
        
        let inputStringAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 11, weight: .regular),
            NSAttributedString.Key.foregroundColor: color,
            NSAttributedString.Key.paragraphStyle: style
        ]
        
        let value = NSAttributedString.init(
            string: Units(bytes: value).getReadableSpeed(base: self.base, unit: self.speedUnit, omitUnits: !self.unitsState),
            attributes: inputStringAttributes
        )
        if self.speedUnit != NetworkSpeedUnitAuto {
            rowWidth = max(rowWidth, value.size().width.rounded(.up) + (Constants.Widget.margin.x*2))
        }
        let rect = CGRect(x: offset.x, y: (height-size)/2 + offset.y + 1, width: rowWidth - (Constants.Widget.margin.x*2), height: size)
        value.draw(with: rect)
        
        return rowWidth
    }
    
    private func drawDot(_ offset: CGPoint, color: NSColor) -> CGFloat {
        var size: CGFloat = 8
        var height: CGFloat = self.frame.height
        
        if self.modeState == "twoRows" {
            size = 6
            height /= 2
        }
        
        var circle = NSBezierPath()
        circle = NSBezierPath(ovalIn: CGRect(x: offset.x, y: (height-size)/2 + offset.y, width: size, height: size))
        color.set()
        circle.fill()
        
        return size
    }
    
    private func drawArrow(_ offset: CGPoint, symbol: String, color: NSColor) -> CGFloat {
        let height = self.frame.height
        let size = height * 0.8
        let scaleFactor = NSScreen.main?.backingScaleFactor ?? 1
        let lineWidth: CGFloat = 1
        let arrowSize: CGFloat = 3 + (scaleFactor/2)
        let x = arrowSize + (lineWidth / 2)
        let y = (height - size)/2
        
        var start: CGPoint = CGPoint(x: offset.x + x, y: y)
        var end: CGPoint = CGPoint(x: offset.x + x, y: size + y)
        if symbol == "D" || symbol == "R" {
            start = CGPoint(x: offset.x + x, y: size + y)
            end = CGPoint(x: offset.x + x, y: y)
        } else if symbol == "U" || symbol == "W" {
            start = CGPoint(x: offset.x + x, y: y)
            end = CGPoint(x: offset.x + x, y: size + y)
        }
        
        let arrow = NSBezierPath()
        arrow.addArrow(
            start: start,
            end: end,
            pointerLineLength: arrowSize,
            arrowAngle: CGFloat(Double.pi / 5)
        )
        
        color.set()
        arrow.lineWidth = lineWidth
        arrow.stroke()
        arrow.close()
        
        return arrowSize
    }
    
    private func drawChar(_ offset: CGPoint, symbol: String, color: NSColor) -> CGFloat {
        let rowHeight: CGFloat = self.frame.height
        let height: CGFloat = 10
        let inputAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 12, weight: .regular),
            NSAttributedString.Key.foregroundColor: color,
            NSAttributedString.Key.paragraphStyle: NSMutableParagraphStyle()
        ]
        let rect = CGRect(x: offset.x, y: offset.y + ((rowHeight-height)/2) + 1, width: 10, height: height)
        let str = NSAttributedString.init(string: symbol, attributes: inputAttributes)
        str.draw(with: rect)
        
        return 10
    }
    
    // MARK: - two rows
    
    private func drawTwoRows() -> CGFloat {
        var width: CGFloat = 7
        var x: CGFloat = 7
        
        if self.iconAlignmentState == "right" {
            x = 0
        }
        if self.icon == "none" {
            x = 0
            width = 0
        }
        
        if self.valueState {
            var rowWidth: CGFloat = self.unitsState ? 44 : 30 // fork: the widest rate, "1023 KB/s", is 43 pt
            let rowHeight: CGFloat = self.frame.height / 2
            let style = NSMutableParagraphStyle()
            style.alignment = self.valueAlignment
            
            let inputStringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 9, weight: .light),
                NSAttributedString.Key.foregroundColor: self.inputColor(self.valueColorState),
                NSAttributedString.Key.paragraphStyle: style
            ]
            let outputStringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 9, weight: .light),
                NSAttributedString.Key.foregroundColor: self.outputColor(self.valueColorState),
                NSAttributedString.Key.paragraphStyle: style
            ]
            
            let inputY: CGFloat = self.displayValueState == "io" ? rowHeight + 1 : 1
            let outputY: CGFloat = self.displayValueState == "io" ? 1 : rowHeight + 1
            
            let input = NSAttributedString.init(
                string: Units(bytes: self.inputValue).getReadableSpeed(base: self.base, unit: self.speedUnit, omitUnits: !self.unitsState),
                attributes: inputStringAttributes
            )
            let output = NSAttributedString.init(
                string: Units(bytes: self.outputValue).getReadableSpeed(base: self.base, unit: self.speedUnit, omitUnits: !self.unitsState),
                attributes: outputStringAttributes
            )
            if self.speedUnit != NetworkSpeedUnitAuto {
                rowWidth = max(rowWidth, max(input.size().width, output.size().width).rounded(.up) + (Constants.Widget.margin.x*2))
            }
            
            var rect = CGRect(x: Constants.Widget.margin.x + x, y: inputY, width: rowWidth - (Constants.Widget.margin.x*2), height: rowHeight)
            input.draw(with: rect)
            
            rect = CGRect(x: Constants.Widget.margin.x + x, y: outputY, width: rowWidth - (Constants.Widget.margin.x*2), height: rowHeight)
            output.draw(with: rect)
            
            width += rowWidth
        }
        
        switch self.icon {
        case "dots":
            self.drawDots(width)
        case "arrows":
            self.drawArrows(width)
        case "chars":
            self.drawChars(width)
        default: break
        }
        
        return width
    }
    
    private func drawDots(_ width: CGFloat) {
        let rowHeight: CGFloat = self.frame.height / 2
        let size: CGFloat = 6
        let y: CGFloat = (rowHeight-size)/2
        let x: CGFloat = self.iconAlignmentState == "left" ? Constants.Widget.margin.x : Constants.Widget.margin.x+(width-6)
        let inputY: CGFloat = self.displayValueState == "io" ? 10.5 : y-0.2
        let outputdY: CGFloat = self.displayValueState == "io" ? y-0.2 : 10.5
        
        var inputCircle = NSBezierPath()
        inputCircle = NSBezierPath(ovalIn: CGRect(x: x, y: inputY, width: size, height: size))
        self.inputColor(self.iconColorState).set()
        inputCircle.fill()
        
        var outputCircle = NSBezierPath()
        outputCircle = NSBezierPath(ovalIn: CGRect(x: x, y: outputdY, width: size, height: size))
        self.outputColor(self.iconColorState).set()
        outputCircle.fill()
    }
    
    private func drawArrows(_ width: CGFloat) {
        let arrowAngle = CGFloat(Double.pi / 5)
        let half = self.frame.size.height / 2
        let scaleFactor = NSScreen.main?.backingScaleFactor ?? 1
        let lineWidth: CGFloat = 1
        let arrowSize: CGFloat = 3 + (scaleFactor/2)
        var x = Constants.Widget.margin.x + arrowSize + (lineWidth / 2)
        if self.iconAlignmentState == "right" {
            x += (width-7)
        }
        
        let inputYStart: CGFloat = self.displayValueState == "io" ? self.frame.size.height : half - Constants.Widget.spacing/2
        let inputYEnd: CGFloat = self.displayValueState == "io" ? (half + Constants.Widget.spacing/2)+1 : 1
        
        let outputYStart: CGFloat = self.displayValueState == "io" ? 0 : half + Constants.Widget.spacing/2
        let uploadYEnd: CGFloat = self.displayValueState == "io" ? (half - Constants.Widget.spacing/2)-1 : self.frame.size.height-1
        
        let inputArrow = NSBezierPath()
        inputArrow.addArrow(
            start: CGPoint(x: x, y: inputYStart),
            end: CGPoint(x: x, y: inputYEnd),
            pointerLineLength: arrowSize,
            arrowAngle: arrowAngle
        )
        
        self.inputColor(self.iconColorState).set()
        inputArrow.lineWidth = lineWidth
        inputArrow.stroke()
        inputArrow.close()
        
        let outputArrow = NSBezierPath()
        outputArrow.addArrow(
            start: CGPoint(x: x, y: outputYStart),
            end: CGPoint(x: x, y: uploadYEnd),
            pointerLineLength: arrowSize,
            arrowAngle: arrowAngle
        )
        
        self.outputColor(self.iconColorState).set()
        outputArrow.lineWidth = lineWidth
        outputArrow.stroke()
        outputArrow.close()
    }
    
    private func drawChars(_ width: CGFloat) {
        let rowHeight: CGFloat = self.frame.height / 2
        let inputY: CGFloat = self.displayValueState == "io" ? rowHeight+1 : 1
        let outputY: CGFloat = self.displayValueState == "io" ? 1 : rowHeight+1
        let x: CGFloat = self.iconAlignmentState == "left" ? Constants.Widget.margin.x : Constants.Widget.margin.x+(width-6)
        
        let inputAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 9, weight: .regular),
            NSAttributedString.Key.foregroundColor: self.inputColor(self.iconColorState),
            NSAttributedString.Key.paragraphStyle: NSMutableParagraphStyle()
        ]
        var rect = CGRect(x: x, y: inputY, width: 8, height: rowHeight)
        var str = NSAttributedString.init(string: self.symbols.input, attributes: inputAttributes)
        str.draw(with: rect)
        
        let outputAttributes = [
            NSAttributedString.Key.font: NSFont.systemFont(ofSize: 9, weight: .regular),
            NSAttributedString.Key.foregroundColor: self.outputColor(self.iconColorState),
            NSAttributedString.Key.paragraphStyle: NSMutableParagraphStyle()
        ]
        rect = CGRect(x: x, y: outputY, width: 8, height: rowHeight)
        str = NSAttributedString.init(string: self.symbols.output, attributes: outputAttributes)
        str.draw(with: rect)
    }
    
    // MARK: - settings
    
    public override func settings() -> NSView {
        let words = (input: localizedString(self.words.input), output: localizedString(self.words.output))
        let valueOptions = SensorsWidgetValue.map { option in
            SettingsOption(option.key, option.value.replacingOccurrences(of: "input", with: words.input).replacingOccurrences(of: "output", with: words.output))
        }
        return hostedSettings(SpeedWidgetSettings(key: "\(self.title)_\(self.type.rawValue)", valueOptions: valueOptions,
                                                  defaults: self.settingsDefaults) { [weak self] in self?.reloadSettings() })
    }

    // Current values, used as defaults so the settings show what the widget shows.
    private var settingsDefaults: SpeedWidgetSettings.Defaults {
        SpeedWidgetSettings.Defaults(
            displayValue: self.displayValueState, mode: self.modeState, icon: self.icon, iconColor: self.iconColorState,
            iconAlignment: self.iconAlignmentState, value: self.valueState, valueColor: self.valueColorState,
            valueAlignment: self.valueAlignmentState, units: self.unitsState, monochrome: self.monochromeState,
            inputColor: self.inputColorState, outputColor: self.outputColorState
        )
    }

    // Re-reads every setting (as init does) after one changed.
    private func reloadSettings() {
        let key = "\(self.title)_\(self.type.rawValue)"
        self.valueState = Store.shared.bool(key: "\(key)_value", defaultValue: self.valueState)
        self.icon = Store.shared.string(key: "\(key)_icon", defaultValue: self.icon)
        self.unitsState = Store.shared.bool(key: "\(key)_units", defaultValue: self.unitsState)
        self.monochromeState = Store.shared.bool(key: "\(key)_monochrome", defaultValue: self.monochromeState)
        self.valueColorState = Store.shared.string(key: "\(key)_valueColor", defaultValue: self.valueColorState)
        self.inputColorState = SColor.fromString(Store.shared.string(key: "\(key)_downloadColor", defaultValue: self.inputColorState.key), defaultValue: self.inputColorState)
        self.outputColorState = SColor.fromString(Store.shared.string(key: "\(key)_uploadColor", defaultValue: self.outputColorState.key), defaultValue: self.outputColorState)
        self.valueAlignmentState = Store.shared.string(key: "\(key)_valueAlignment", defaultValue: self.valueAlignmentState)
        self.modeState = Store.shared.string(key: "\(key)_mode", defaultValue: self.modeState)
        self.iconAlignmentState = Store.shared.string(key: "\(key)_iconAlignment", defaultValue: self.iconAlignmentState)
        self.iconColorState = Store.shared.string(key: "\(key)_iconColor", defaultValue: self.iconColorState)
        self.displayValueState = Store.shared.string(key: "\(key)_displayValue", defaultValue: self.displayValueState)
        self.display()
    }

    // Redraws only when what the widget shows changes: each rate as printed, and whether it is
    // under 1 KB/s (which picks the colors). Raw byte counts differ on nearly every reading.
    public func setValue(input: Int64, output: Int64) {
        let input = abs(input)
        let output = abs(output)
        let base = self.base, unit = self.speedUnit, omitUnits = !self.unitsState
        func shown(_ value: Int64) -> String {
            Units(bytes: value).getReadableSpeed(base: base, unit: unit, omitUnits: omitUnits) + (value < 1024 ? "<" : "")
        }
        let updated = self.queue.sync { () -> Bool in
            let changed = shown(self._inputValue) != shown(input) || shown(self._outputValue) != shown(output)
            self._inputValue = input
            self._outputValue = output
            return changed
        }
        
        if updated {
            DispatchQueue.main.async(execute: {
                self.needsDisplay = true
            })
        }
    }
}

// The speed widget's options. Some rows only apply while another option is set: the display mode
// to values showing both directions, the pictogram's color and alignment to a pictogram, the
// value's color and alignment to a shown value.
private struct SpeedWidgetSettings: View {
    struct Defaults {
        let displayValue: String
        let mode: String
        let icon: String
        let iconColor: String
        let iconAlignment: String
        let value: Bool
        let valueColor: String
        let valueAlignment: String
        let units: Bool
        let monochrome: Bool
        let inputColor: SColor
        let outputColor: SColor
    }

    let key: String
    let valueOptions: [SettingsOption]
    let defaults: Defaults
    let changed: () -> Void

    @State private var displayValue: String
    @State private var mode: String
    @State private var icon: String
    @State private var value: Bool

    init(key: String, valueOptions: [SettingsOption], defaults: Defaults, changed: @escaping () -> Void) {
        self.key = key
        self.valueOptions = valueOptions
        self.defaults = defaults
        self.changed = changed
        self._displayValue = State(initialValue: Store.shared.string(key: "\(key)_displayValue", defaultValue: defaults.displayValue))
        self._mode = State(initialValue: Store.shared.string(key: "\(key)_mode", defaultValue: defaults.mode))
        self._icon = State(initialValue: Store.shared.string(key: "\(key)_icon", defaultValue: defaults.icon))
        self._value = State(initialValue: Store.shared.bool(key: "\(key)_value", defaultValue: defaults.value))
    }

    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                self.picker("Value", self.$displayValue, self.valueOptions)
                self.picker("Display mode", self.$mode, .list(SensorsWidgetMode.filter { $0.key == "oneRow" || $0.key == "twoRows" }))
                    .disabled(self.displayValue.count <= 1)
            }
            SettingsSection {
                self.picker("Pictogram", self.$icon, .list(SpeedPictogram))
                SettingsPicker("Colorize", key: "\(self.key)_iconColor", defaultValue: self.defaults.iconColor,
                               options: .list(SpeedPictogramColor.filter { $0.key != "none" }), onChange: self.changed)
                    .disabled(self.icon == "none")
                SettingsPicker("Alignment", key: "\(self.key)_iconAlignment", defaultValue: self.defaults.iconAlignment,
                               options: .list(Alignments.filter { $0.key != "center" }), onChange: self.changed)
                    .disabled(self.icon == "none")
            }
            SettingsSection {
                SettingsRow("Value") {
                    Toggle("", isOn: self.$value).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                SettingsPicker("Colorize value", key: "\(self.key)_valueColor", defaultValue: self.defaults.valueColor,
                               options: .list(SpeedPictogramColor), onChange: self.changed)
                    .disabled(!self.value)
                SettingsPicker("Alignment", key: "\(self.key)_valueAlignment", defaultValue: self.defaults.valueAlignment,
                               options: .list(Alignments), onChange: self.changed)
                    .disabled(!self.value)
                SettingsToggle("Units", key: "\(self.key)_units", defaultValue: self.defaults.units, onChange: self.changed)
            }
            SettingsSection {
                SettingsToggle("Monochrome accent", key: "\(self.key)_monochrome", defaultValue: self.defaults.monochrome, onChange: self.changed)
                SettingsColorPicker("Color of download", key: "\(self.key)_downloadColor", defaultValue: self.defaults.inputColor, onChange: self.changed)
                SettingsColorPicker("Color of upload", key: "\(self.key)_uploadColor", defaultValue: self.defaults.outputColor, onChange: self.changed)
            }
        }
        .onChange(of: self.displayValue) { _, value in
            // A single direction fits only in one row.
            if value.count == 1 { self.mode = "oneRow" }
            Store.shared.set(key: "\(self.key)_displayValue", value: value)
            self.changed()
        }
        .onChange(of: self.mode) { _, value in
            Store.shared.set(key: "\(self.key)_mode", value: value)
            self.changed()
        }
        .onChange(of: self.icon) { _, value in
            Store.shared.set(key: "\(self.key)_icon", value: value)
            self.changed()
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: "\(self.key)_value", value: value)
            self.changed()
        }
    }

    private func picker(_ title: String, _ selection: Binding<String>, _ options: [SettingsOption]) -> some View {
        SettingsRow(title) {
            Picker("", selection: selection) {
                ForEach(options, id: \.key) { Text(localizedString($0.title)).tag($0.key) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}
