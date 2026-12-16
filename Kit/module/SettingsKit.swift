import Cocoa
import SwiftUI

// Shared SwiftUI building blocks for settings screens. Controls read their value from `Store`, write
// it back on change and then call `onChange`, so a module's settings are a list of declarations.
// Each control's accessibility identifier is the Store key it writes, which UI tests rely on.

// MARK: - Hosting

// Hosts a module's SwiftUI settings in the settings window. `load(widgets:)` is called again when the
// active widgets change, since some options only apply to certain widgets.
open class SwiftUISettings: NSStackView, Settings_v {
    private var host: NSHostingView<AnyView>?

    public init() {
        super.init(frame: .zero)
        self.orientation = .vertical
        self.alignment = .leading
    }

    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    open func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(SwiftUI.EmptyView())
    }

    public func load(widgets: [widget_t]) {
        let view = AnyView(self.makeView(widgets: widgets).frame(maxWidth: .infinity, alignment: .leading))
        if let host = self.host {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = [.intrinsicContentSize]
            self.addArrangedSubview(host)
            host.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
            self.host = host
        }
    }
}

// MARK: - Layout

// A group of rows on a rounded background, like System Settings.
public struct SettingsSection<Content: View>: View {
    private let title: String?
    private let content: Content

    public init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = self.title {
                Text(localizedString(title))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0) {
                Group(subviews: self.content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().padding(.horizontal, 10) }
                        row
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// A labelled row; `help` adds a button next to the title that shows the help panel.
public struct SettingsRow<Control: View>: View {
    private let title: String
    private let help: HelpHUD?
    private let control: Control

    public init(_ title: String, help: HelpHUD? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.help = help
        self.control = control()
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(localizedString(self.title))
            if let help = self.help {
                Button(action: { help.show() }) { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            self.control
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
    }
}

// MARK: - Options

public struct SettingsOption: Hashable, Sendable {
    public let key: String
    public let title: String

    public init(_ key: String, _ title: String) {
        self.key = key
        self.title = title
    }

    public init(_ value: KeyValue_p) {
        self.key = value.key
        self.title = value.value
    }

    public static func list(_ values: [KeyValue_p]) -> [SettingsOption] {
        values.map(SettingsOption.init)
    }

    public static func numbers(_ values: [Int]) -> [SettingsOption] {
        values.map { SettingsOption("\($0)", "\($0)") }
    }
}

// MARK: - Store-backed controls

public struct SettingsToggle: View {
    private let title: String
    private let key: String
    private let onChange: () -> Void
    @State private var value: Bool

    public init(_ title: String, key: String, defaultValue: Bool, onChange: @escaping () -> Void = {}) {
        self.title = title
        self.key = key
        self.onChange = onChange
        self._value = State(initialValue: Store.shared.bool(key: key, defaultValue: defaultValue))
    }

    public var body: some View {
        SettingsRow(self.title) {
            Toggle("", isOn: self.$value)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityIdentifier(self.key)
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: self.key, value: value)
            self.onChange()
        }
    }
}

// A menu of options stored as the option's key (a string).
public struct SettingsPicker: View {
    private let title: String
    private let key: String
    private let options: [SettingsOption]
    private let help: HelpHUD?
    private let onChange: () -> Void
    @State private var value: String

    public init(_ title: String, key: String, defaultValue: String, options: [SettingsOption], help: HelpHUD? = nil, onChange: @escaping () -> Void = {}) {
        self.title = title
        self.key = key
        self.options = options
        self.help = help
        self.onChange = onChange
        self._value = State(initialValue: Store.shared.string(key: key, defaultValue: defaultValue))
    }

    public var body: some View {
        SettingsRow(self.title, help: self.help) {
            Picker("", selection: self.$value) {
                ForEach(self.options, id: \.key) { option in
                    Text(localizedString(option.title)).tag(option.key)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(self.key)
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: self.key, value: value)
            self.onChange()
        }
    }
}

// A menu of numbers stored as an integer; `onChange` gets the new value.
public struct SettingsIntPicker: View {
    private let title: String
    private let key: String
    private let options: [SettingsOption]
    private let onChange: (Int) -> Void
    @State private var value: Int

    public init(_ title: String, key: String, defaultValue: Int, options: [SettingsOption], onChange: @escaping (Int) -> Void = { _ in }) {
        self.title = title
        self.key = key
        self.options = options
        self.onChange = onChange
        self._value = State(initialValue: Store.shared.int(key: key, defaultValue: defaultValue))
    }

    public var body: some View {
        SettingsRow(self.title) {
            Picker("", selection: self.$value) {
                ForEach(self.options, id: \.key) { option in
                    Text(localizedString(option.title)).tag(Int(option.key) ?? 0)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(self.key)
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: self.key, value: value)
            self.onChange(value)
        }
    }
}

public struct SettingsTextField: View {
    private let title: String
    private let key: String
    private let placeholder: String
    private let help: HelpHUD?
    private let onChange: () -> Void
    @State private var value: String

    public init(_ title: String, key: String, defaultValue: String, placeholder: String = "", help: HelpHUD? = nil, onChange: @escaping () -> Void = {}) {
        self.title = title
        self.key = key
        self.placeholder = placeholder
        self.help = help
        self.onChange = onChange
        self._value = State(initialValue: Store.shared.string(key: key, defaultValue: defaultValue))
    }

    public var body: some View {
        SettingsRow(self.title, help: self.help) {
            TextField(localizedString(self.placeholder), text: self.$value)
                .textFieldStyle(.roundedBorder)
                .frame(width: 250)
                .accessibilityIdentifier(self.key)
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: self.key, value: value)
            self.onChange()
        }
    }
}

public extension Array where Element == SettingsOption {
    static func list(_ values: [KeyValue_p]) -> [SettingsOption] { SettingsOption.list(values) }
    static func numbers(_ values: [Int]) -> [SettingsOption] { SettingsOption.numbers(values) }
}

// MARK: - Thresholds

// A switch with a number (and optionally a unit) that only matters while it is on, e.g. "notify
// when usage is above 75%". The number and unit show only while the switch is on.
public struct SettingsThreshold: View {
    private let title: String
    private let stateKey: String
    private let valueKey: String
    private let unitKey: String?
    private let range: ClosedRange<Int>
    private let suffix: String?
    private let units: [SettingsOption]
    @State private var on: Bool
    @State private var value: Int
    @State private var unit: String

    public init(_ title: String, stateKey: String, valueKey: String, defaultValue: Int = 75, range: ClosedRange<Int> = 1...100,
                suffix: String? = "%", unitKey: String? = nil, units: [SettingsOption] = [], defaultUnit: String = "") {
        self.title = title
        self.stateKey = stateKey
        self.valueKey = valueKey
        self.unitKey = unitKey
        self.range = range
        self.suffix = suffix
        self.units = units
        self._on = State(initialValue: Store.shared.bool(key: stateKey, defaultValue: false))
        self._value = State(initialValue: Store.shared.int(key: valueKey, defaultValue: defaultValue))
        self._unit = State(initialValue: unitKey.map { Store.shared.string(key: $0, defaultValue: defaultUnit) } ?? defaultUnit)
    }

    public var body: some View {
        SettingsRow(self.title) {
            if self.on {
                Stepper(value: self.$value, in: self.range) {
                    TextField("", value: self.$value, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 46)
                        .textFieldStyle(.roundedBorder)
                }
                if !self.units.isEmpty {
                    Picker("", selection: self.$unit) {
                        ForEach(self.units, id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                    }
                    .labelsHidden().fixedSize()
                } else if let suffix = self.suffix {
                    Text(suffix).foregroundStyle(.secondary)
                }
            }
            Toggle("", isOn: self.$on).toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityIdentifier(self.stateKey)
        }
        .onChange(of: self.on) { _, value in Store.shared.set(key: self.stateKey, value: value) }
        .onChange(of: self.value) { _, value in
            let clamped = min(max(value, self.range.lowerBound), self.range.upperBound)
            if clamped != value { self.value = clamped; return }
            Store.shared.set(key: self.valueKey, value: value)
        }
        .onChange(of: self.unit) { _, value in
            if let key = self.unitKey { Store.shared.set(key: key, value: value) }
        }
    }
}

// A switch with a menu that only matters while it is on.
public struct SettingsSwitchedPicker: View {
    private let title: String
    private let stateKey: String
    private let valueKey: String
    private let options: [SettingsOption]
    @State private var on: Bool
    @State private var value: String

    public init(_ title: String, stateKey: String, valueKey: String, defaultValue: String, options: [SettingsOption]) {
        self.title = title
        self.stateKey = stateKey
        self.valueKey = valueKey
        self.options = options
        self._on = State(initialValue: Store.shared.bool(key: stateKey, defaultValue: false))
        self._value = State(initialValue: Store.shared.string(key: valueKey, defaultValue: defaultValue))
    }

    public var body: some View {
        SettingsRow(self.title) {
            if self.on {
                Picker("", selection: self.$value) {
                    ForEach(self.options, id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                }
                .labelsHidden().fixedSize()
            }
            Toggle("", isOn: self.$on).toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityIdentifier(self.stateKey)
        }
        .onChange(of: self.on) { _, value in Store.shared.set(key: self.stateKey, value: value) }
        .onChange(of: self.value) { _, value in Store.shared.set(key: self.valueKey, value: value) }
    }
}

// MARK: - Keyboard shortcut

// The shortcut recorder (AppKit) in a settings row.
public struct SettingsShortcut: View {
    private let title: String
    private let value: [UInt16]
    private let onChange: ([UInt16]) -> Void

    public init(_ title: String = "Keyboard shortcut", value: [UInt16], onChange: @escaping ([UInt16]) -> Void) {
        self.title = title
        self.value = value
        self.onChange = onChange
    }

    public var body: some View {
        SettingsRow(self.title) {
            ShortcutRecorder(value: self.value, onChange: self.onChange).fixedSize()
        }
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let value: [UInt16]
    let onChange: ([UInt16]) -> Void

    func makeNSView(context: Context) -> KeyboardShartcutView {
        KeyboardShartcutView(callback: self.onChange, value: self.value)
    }

    func updateNSView(_ view: KeyboardShartcutView, context: Context) {}
}

// Hosts a SwiftUI settings page as an NSView (for the settings window's tabs).
@MainActor
public func hostedSettings<V: View>(_ view: V) -> NSView {
    let host = NSHostingView(rootView: view.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Constants.Settings.margin))
    host.sizingOptions = [.intrinsicContentSize]
    return host
}

// MARK: - Colors

// A menu of named colors with swatches, stored as the color's key.
public struct SettingsColorPicker: View {
    private let title: String
    private let key: String
    private let options: [SColor]
    private let onChange: () -> Void
    @State private var value: String

    public init(_ title: String, key: String, defaultValue: SColor, options: [SColor] = SColor.allColors, onChange: @escaping () -> Void = {}) {
        self.title = title
        self.key = key
        self.options = options.filter { !$0.key.hasPrefix("separator") }
        self.onChange = onChange
        self._value = State(initialValue: Store.shared.string(key: key, defaultValue: defaultValue.key))
    }

    public var body: some View {
        SettingsRow(self.title) {
            Picker("", selection: self.$value) {
                ForEach(self.options, id: \.key) { color in
                    SwiftUI.Label {
                        Text(localizedString(color.value))
                    } icon: {
                        Image(nsImage: SettingsColorPicker.swatch(color.additional as? NSColor))
                    }
                    .tag(color.key)
                }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(self.key)
        }
        .onChange(of: self.value) { _, value in
            Store.shared.set(key: self.key, value: value)
            self.onChange()
        }
    }

    private static func swatch(_ color: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            (color ?? .clear).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).stroke()
            return true
        }
    }
}

// MARK: - Exclusive switches

// Two switches where turning one on turns the other off (e.g. a widget's box and frame).
public struct SettingsExclusiveToggles: View {
    private let firstTitle: String
    private let firstKey: String
    private let secondTitle: String
    private let secondKey: String
    private let onChange: () -> Void
    @State private var first: Bool
    @State private var second: Bool

    public init(_ firstTitle: String, firstKey: String, firstDefault: Bool,
                _ secondTitle: String, secondKey: String, secondDefault: Bool, onChange: @escaping () -> Void = {}) {
        self.firstTitle = firstTitle
        self.firstKey = firstKey
        self.secondTitle = secondTitle
        self.secondKey = secondKey
        self.onChange = onChange
        self._first = State(initialValue: Store.shared.bool(key: firstKey, defaultValue: firstDefault))
        self._second = State(initialValue: Store.shared.bool(key: secondKey, defaultValue: secondDefault))
    }

    public var body: some View {
        Group {
            SettingsRow(self.firstTitle) {
                Toggle("", isOn: self.$first).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            SettingsRow(self.secondTitle) {
                Toggle("", isOn: self.$second).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
        .onChange(of: self.first) { _, on in
            if on { self.second = false }
            self.save()
        }
        .onChange(of: self.second) { _, on in
            if on { self.first = false }
            self.save()
        }
    }

    private func save() {
        Store.shared.set(key: self.firstKey, value: self.first)
        Store.shared.set(key: self.secondKey, value: self.second)
        self.onChange()
    }
}

// MARK: - Window placement

// The screen new windows open on: the main one, or under UI tests (`--ui-testing`) another screen
// when there is one, out of the way of whoever is using the Mac.
@MainActor
public var windowScreen: NSScreen? {
    if Store.uiTesting, let other = NSScreen.screens.first(where: { $0 != NSScreen.main }) {
        return other
    }
    return NSScreen.main
}

// Where to put a window of `size` so it sits centered (a little above middle) on `screen`.
@MainActor
public func centeredOrigin(for size: NSSize, on screen: NSScreen) -> NSPoint {
    let frame = screen.visibleFrame
    return NSPoint(x: frame.minX + (frame.width - size.width) / 2, y: frame.minY + (frame.height - size.height) / 1.75)
}
