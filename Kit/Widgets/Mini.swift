import Cocoa
import SwiftUI

public class Mini: WidgetWrapper {
    private var labelState: Bool = true
    private var colorState: SColor = .monochrome
    private var alignmentState: String = "left"
    
    private var colors: [SColor] = SColor.allCases
    
    private var _value: Double = 0
    private var _pressureLevel: RAMPressure = .normal
    private var _colorZones: colorZones = (0.6, 0.8)
    private var _suffix: String = "%"
    
    private var defaultLabel: String
    private var _label: String
    
    // Fits the label and a two-digit value ("00%" in fixed-width digits), growing only while the
    // value shows 100: the old fixed 31-36 pt left most short values' space empty and spread the
    // menu bar out. Digits are fixed-width so the width doesn't move as the value changes.
    private func fittedWidth(value: Double, label: String, suffix: String) -> CGFloat {
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: self.labelState ? 12 : 14, weight: .regular)
        let widest = Int(value.rounded(toPlaces: 2) * 100) >= 100 ? "100" : "00"
        var width = ((widest + suffix) as NSString).size(withAttributes: [.font: valueFont]).width
        if self.labelState {
            width = max(width, (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 7, weight: .light)]).width)
        }
        return ceil(width) + 1 + (2*Constants.Widget.margin.x)
    }
    
    private var alignment: NSTextAlignment {
        if let alignmentPair = Alignments.first(where: { $0.key == self.alignmentState }) {
            return alignmentPair.additional as? NSTextAlignment ?? .left
        }
        return .left
    }
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        var widgetTitle: String = title
        if config != nil {
            var configuration = config!
            
            if preview {
                if let previewConfig = config!["Preview"] as? NSDictionary {
                    configuration = previewConfig
                    if let value = configuration["Value"] as? String {
                        self._value = Double(value) ?? 0
                    }
                }
            }
            
            if let titleFromConfig = configuration["Title"] as? String {
                widgetTitle = titleFromConfig
            }
            if let label = configuration["Label"] as? Bool {
                self.labelState = label
            }
            if let unsupportedColors = configuration["Unsupported colors"] as? [String] {
                self.colors = self.colors.filter{ !unsupportedColors.contains($0.key) }
            }
            if let color = configuration["Color"] as? String {
                if let defaultColor = self.colors.first(where: { $0.key == color }) {
                    self.colorState = defaultColor
                }
            }
        }
        
        self.defaultLabel = widgetTitle
        self._label = widgetTitle
        super.init(.mini, title: widgetTitle, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: Constants.Widget.width + (2*Constants.Widget.margin.x),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        
        self.canDrawConcurrently = true
        
        if !preview {
            self.colorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_color", defaultValue: self.colorState.key))
            self.labelState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_label", defaultValue: self.labelState)
            self.alignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_alignment", defaultValue: self.alignmentState)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        var value: Double = 0
        var pressureLevel: RAMPressure = .normal
        var colorZones: colorZones = (0.6, 0.8)
        var label: String = ""
        var suffix: String = ""
        self.queue.sync {
            value = self._value
            pressureLevel = self._pressureLevel
            colorZones = self._colorZones
            label = self._label
            suffix = self._suffix
        }
        
        let valueSize: CGFloat = self.labelState ? 12 : 14
        let width = self.fittedWidth(value: value, label: label, suffix: suffix)
        var origin: CGPoint = CGPoint(x: Constants.Widget.margin.x, y: (Constants.Widget.height-valueSize)/2)
        let style = NSMutableParagraphStyle()
        style.alignment = self.labelState ? self.alignment : .center
        
        if self.labelState {
            let style = NSMutableParagraphStyle()
            style.alignment = self.alignment
            
            let stringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 7, weight: .light),
                NSAttributedString.Key.foregroundColor: self.isDarkMode ? NSColor.white : NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
            let rect = CGRect(x: origin.x, y: 12, width: width - (Constants.Widget.margin.x*2), height: 7)
            let str = NSAttributedString.init(string: label, attributes: stringAttributes)
            str.draw(with: rect)
            
            origin.y = 1
        }
        
        var color: NSColor = .controlAccentColor
        switch self.colorState {
        case .systemAccent: color = .controlAccentColor
        case .utilization: color = value.usageColor(zones: colorZones, reversed: self.title == "BAT")
        case .pressure: color = pressureLevel.pressureColor()
        case .monochrome: color = (self.isDarkMode ? NSColor.white : NSColor.black)
        default: color = self.colorState.additional as? NSColor ?? .controlAccentColor
        }
        
        let stringAttributes = [
            NSAttributedString.Key.font: NSFont.monospacedDigitSystemFont(ofSize: valueSize, weight: .regular),
            NSAttributedString.Key.foregroundColor: color,
            NSAttributedString.Key.paragraphStyle: style
        ]
        let rect = CGRect(x: origin.x, y: origin.y, width: width - (Constants.Widget.margin.x*2), height: valueSize+1)
        let str = NSAttributedString.init(string: "\(Int(value.rounded(toPlaces: 2) * 100))\(suffix)", attributes: stringAttributes)
        str.draw(with: rect)
        
        self.setWidth(width)
    }
    
    // Redraws only when what the widget shows changes: the whole percent it prints and the color
    // zone it is in. A redraw is a Core Animation commit to the window server, the largest part
    // of macmon's cost at rest, and most readings print the same number as the last.
    public func setValue(_ newValue: Double) {
        let updated = self.queue.sync { () -> Bool in
            let zones = self._colorZones
            func shown(_ value: Double) -> (Int, Int) {
                (Int(value.rounded(toPlaces: 2) * 100), value < zones.orange ? 0 : value < zones.red ? 1 : 2)
            }
            let changed = shown(self._value) != shown(newValue)
            self._value = newValue
            return changed
        }
        guard updated else { return }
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
    
    public func setTitle(_ newTitle: String?) {
        var title = self.defaultLabel
        if let new = newTitle {
            title = new
        }
        let updated = self.queue.sync { () -> Bool in
            guard self._label != title else { return false }
            self._label = title
            return true
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setColorZones(_ newColorZones: colorZones) {
        let updated = self.queue.sync { () -> Bool in
            guard self._colorZones != newColorZones else { return false }
            self._colorZones = newColorZones
            return true
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setSuffix(_ newSuffix: String) {
        let updated = self.queue.sync { () -> Bool in
            guard self._suffix != newSuffix else { return false }
            self._suffix = newSuffix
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
                SettingsColorPicker("Color", key: "\(key)_color", defaultValue: self.colorState, options: self.colors) { [weak self] in
                    guard let self else { return }
                    self.colorState = SColor.fromString(Store.shared.string(key: "\(key)_color", defaultValue: self.colorState.key), defaultValue: self.colorState)
                    self.display()
                }
                SettingsPicker("Alignment", key: "\(key)_alignment", defaultValue: self.alignmentState, options: .list(Alignments)) { [weak self] in
                    guard let self else { return }
                    self.alignmentState = Store.shared.string(key: "\(key)_alignment", defaultValue: self.alignmentState)
                    self.display()
                }
            }
        })
    }
}
