//  Sensors.swift

import Cocoa
import SwiftUI

public struct Stack_t: KeyValue_p {
    public var key: String
    public var value: String
    public var label: String?
    
    var index: Int {
        get { Store.shared.int(key: "stack_\(self.key)_index", defaultValue: -1) }
        set { Store.shared.set(key: "stack_\(self.key)_index", value: newValue) }
    }
    
    public init(key: String, value: String, label: String? = nil) {
        self.key = key
        self.value = value
        self.label = label
    }
}

public class StackWidget: WidgetWrapper {
    private var modeState: StackMode = .auto
    private var fixedSizeState: Bool = false
    private var monospacedFontState: Bool = false
    private var alignmentState: String = "left"
    
    private var values: [Stack_t] = []
    private var stickyWidths: [String: CGFloat] = [:]
    private let textCache = WidgetTextCache(limit: 256)
    
    private var oneRowWidth: CGFloat = 45
    private var twoRowWidth: CGFloat = 32
    
    private let order = StackOrderModel()
    
    private var alignment: NSTextAlignment {
        if let alignmentPair = Alignments.first(where: { $0.key == self.alignmentState }) {
            return alignmentPair.additional as? NSTextAlignment ?? .left
        }
        return .left
    }
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        if let config, preview {
            if let previewConfig = config["Preview"] as? NSDictionary {
                if let value = previewConfig["Values"] as? String {
                    for (i, value) in value.split(separator: ",").enumerated() {
                        self.values.append(Stack_t(key: "\(i)", value: String(value)))
                    }
                }
            }
        }
        
        super.init(.stack, title: title, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: Constants.Widget.width,
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        
        if !preview {
            self.modeState = StackMode(rawValue: Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_mode", defaultValue: self.modeState.rawValue)) ?? .auto
            self.fixedSizeState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_size", defaultValue: self.fixedSizeState)
            self.monospacedFontState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_monospacedFont", defaultValue: self.monospacedFontState)
            self.alignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_alignment", defaultValue: self.alignmentState)
        }
        
        self.order.items = self.values
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        var values: [Stack_t] = []
        var mode: StackMode = .auto
        self.queue.sync {
            values = self.values
            mode = self.modeState
        }
        
        guard !values.isEmpty else {
            self.setWidth(0)
            return
        }
        
        let num: Int = Int(round(Double(values.count) / 2))
        var totalWidth: CGFloat = Constants.Widget.spacing  // opening space
        var x: CGFloat = Constants.Widget.spacing
        
        var i = 0
        while i < values.count {
            switch mode {
            case .auto, .twoRows:
                let firstElement: Stack_t = values[i]
                let secondElement: Stack_t? = values.indices.contains(i+1) ? values[i+1] : nil
                
                var width: CGFloat = 0
                if mode == .auto && secondElement == nil {
                    width += self.drawOneRow(x, firstElement)
                } else {
                    width += self.drawTwoRows(x, firstElement, secondElement)
                }
                
                x += width
                totalWidth += width
                
                if num != 1 && (i/2) != num {
                    x += Constants.Widget.spacing
                    totalWidth += Constants.Widget.spacing
                }
                
                i += 1
            case .oneRow:
                let width = self.drawOneRow(x, values[i])
                
                x += width
                totalWidth += width
                
                // add margins between columns
                if values.count != 1 && i != values.count {
                    x += Constants.Widget.spacing
                    totalWidth += Constants.Widget.spacing
                }
            }
            
            i += 1
        }
        totalWidth += Constants.Widget.spacing // closing space
        
        guard abs(self.frame.width - totalWidth) > 2 else { return }
        self.setWidth(totalWidth)
    }
    
    private func drawOneRow(_ x: CGFloat, _ element: Stack_t) -> CGFloat {
        var monospacedFontState: Bool = false
        var fixedSizeState: Bool = false
        var alignment: NSTextAlignment = .left
        self.queue.sync {
            monospacedFontState = self.monospacedFontState
            fixedSizeState = self.fixedSizeState
            alignment = self.alignment
        }
        
        let entry = self.textCache.entry(element.value, key: "one|\(monospacedFontState)|\(alignment.rawValue)") {
            let font: NSFont = monospacedFontState
                ? NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                : NSFont.systemFont(ofSize: 13, weight: .regular)
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            return [
                NSAttributedString.Key.font: font,
                NSAttributedString.Key.foregroundColor: NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
        }
        
        var width: CGFloat = self.oneRowWidth
        if !fixedSizeState {
            let key = "one|\(element.key)"
            width = max(entry.width.rounded(.up) + 2, self.stickyWidths[key] ?? 0)
            self.stickyWidths[key] = width
        }
        
        let rect = CGRect(x: x, y: (Constants.Widget.height-13)/2, width: width, height: 13)
        entry.string.draw(with: rect)
        
        return width
    }
    
    private func drawTwoRows(_ x: CGFloat, _ topElement: Stack_t, _ bottomElement: Stack_t?) -> CGFloat {
        let rowHeight: CGFloat = self.frame.height / 2
        var monospacedFontState: Bool = false
        var fixedSizeState: Bool = false
        var alignment: NSTextAlignment = .left
        self.queue.sync {
            monospacedFontState = self.monospacedFontState
            fixedSizeState = self.fixedSizeState
            alignment = self.alignment
        }
        
        let key = "two|\(monospacedFontState)|\(alignment.rawValue)"
        let attributes: () -> [NSAttributedString.Key: Any] = {
            let font: NSFont = monospacedFontState
                ? NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .light)
                : NSFont.systemFont(ofSize: 10, weight: .light)
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            return [
                NSAttributedString.Key.font: font,
                NSAttributedString.Key.foregroundColor: NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
        }
        
        let top = self.textCache.entry(topElement.value, key: key, attributes: attributes)
        let bottom = bottomElement.map { self.textCache.entry($0.value, key: key, attributes: attributes) }
        
        var width: CGFloat = self.twoRowWidth
        if !fixedSizeState {
            let key = "two|\(topElement.key)|\(bottomElement?.key ?? "")"
            width = max(max(20, max(top.width, bottom?.width ?? 0)).rounded(.up) + 2, self.stickyWidths[key] ?? 0)
            self.stickyWidths[key] = width
        }
        
        top.string.draw(with: CGRect(x: x, y: rowHeight+1, width: width, height: rowHeight))
        if let bottom {
            bottom.string.draw(with: CGRect(x: x, y: 1, width: width, height: rowHeight))
        }
        
        return width
    }
    
    public func setValues(_ values: [Stack_t]) {
        DispatchQueue.main.async(execute: {
            var tableNeedsToBeUpdated: Bool = false
            
            self.queue.sync {
                values.forEach { (p: Stack_t) in
                    if let idx = self.values.firstIndex(where: { $0.key == p.key }) {
                        self.values[idx].value = p.value
                        return
                    }
                    tableNeedsToBeUpdated = true
                    self.values.append(p)
                }
                
                let diff = self.values.filter({ v in values.contains(where: { $0.key == v.key }) })
                if diff.count != self.values.count {
                    tableNeedsToBeUpdated = true
                }
                self.values = diff.sorted(by: { $0.index < $1.index })
            }
            
            if tableNeedsToBeUpdated {
                self.order.items = self.queue.sync { self.values }
            }
            self.needsDisplay = true
        })
    }
    
    // MARK: - Settings
    
    public override func settings() -> NSView {
        let key = "\(self.title)_\(self.type.rawValue)"
        return hostedSettings(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsPicker("Display mode", key: "\(key)_mode", defaultValue: self.modeState.rawValue, options: .list(SensorsWidgetMode)) { [weak self] in
                    guard let self else { return }
                    let mode = StackMode(rawValue: Store.shared.string(key: "\(key)_mode", defaultValue: self.modeState.rawValue)) ?? .auto
                    self.queue.sync { self.modeState = mode }
                    self.display()
                }
                SettingsToggle("Monospaced font", key: "\(key)_monospacedFont", defaultValue: self.monospacedFontState) { [weak self] in
                    guard let self else { return }
                    let state = Store.shared.bool(key: "\(key)_monospacedFont", defaultValue: self.monospacedFontState)
                    self.queue.sync { self.monospacedFontState = state }
                    self.display()
                }
                SettingsPicker("Alignment", key: "\(key)_alignment", defaultValue: self.alignmentState, options: .list(Alignments)) { [weak self] in
                    guard let self else { return }
                    let alignment = Store.shared.string(key: "\(key)_alignment", defaultValue: self.alignmentState)
                    self.queue.sync { self.alignmentState = alignment }
                    self.display()
                }
                if self.title != "Clock" {
                    SettingsToggle("Static width", key: "\(key)_size", defaultValue: self.fixedSizeState) { [weak self] in
                        guard let self else { return }
                        let state = Store.shared.bool(key: "\(key)_size", defaultValue: self.fixedSizeState)
                        self.queue.sync { self.fixedSizeState = state }
                        self.display()
                    }
                }
            }
            StackOrderSettings(model: self.order) { [weak self] from, to in self?.move(from, to) }
        })
    }

    // Swaps two values in the widget's order and remembers the new order.
    private func move(_ from: Int, _ to: Int) {
        var list = self.queue.sync { self.values }
        guard list.indices.contains(from), list.indices.contains(to) else { return }
        list.swapAt(from, to)
        for i in list.indices { list[i].index = i }
        self.queue.sync { self.values = list }
        self.order.items = list
        self.display()
    }
}

// The values the widget shows, in order; updated when the set of values changes.
@Observable
final class StackOrderModel {
    var items: [Stack_t] = []
}

private struct StackOrderSettings: View {
    let model: StackOrderModel
    let move: (Int, Int) -> Void

    var body: some View {
        if !self.model.items.isEmpty {
            SettingsSection("Order") {
                ForEach(Array(self.model.items.enumerated()), id: \.element.key) { index, item in
                    HStack(spacing: 8) {
                        Text(item.label ?? item.key).lineLimit(1)
                        Spacer()
                        Button { self.move(index, index - 1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.plain).disabled(index == 0)
                        Button { self.move(index, index + 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.plain).disabled(index == self.model.items.count - 1)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                }
            }
        }
    }
}
