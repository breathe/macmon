import Cocoa
import SwiftUI
import Kit


// The clocks: name, format, time zone, calendar, and whether each shows in the menu bar widget.
internal class Settings: SwiftUISettings {
    public var callback: (() -> Void) = {}
    private let title: String
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(ClockSettingsView(key: "\(self.title)_list"))
    }
}

private struct ClockSettingsView: View {
    let key: String
    @State private var clocks: [Clock_t]
    
    private let zones = SettingsOption.list(Clock.zones.filter { $0.key != "separator" })
    private let calendars = SettingsOption.list(Clock.calendars.filter { $0.key != "separator" })
    
    init(key: String) {
        self.key = key
        let saved = Store.shared.data(key: key).flatMap { try? JSONDecoder().decode([Clock_t].self, from: $0) } ?? []
        self._clocks = State(initialValue: saved.isEmpty ? [Clock.local] : saved)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: Constants.Settings.margin) {
            SettingsSection("Clocks") {
                ForEach(self.$clocks, id: \.id) { $clock in
                    ClockRowEditor(clock: $clock, zones: self.zones, calendars: self.calendars,
                                   canDelete: self.clocks.count > 1) {
                        self.clocks.removeAll { $0.id == clock.id }
                    }
                }
            }
            HStack {
                Button(localizedString("Add clock")) {
                    self.clocks.append(Clock_t(name: "\(localizedString("Clock")) \(self.clocks.count)", format: Clock.local.format, tz: Clock.local.tz))
                }
                Spacer()
                Link(localizedString("Date format reference"), destination: URL(string: "https://www.nsdateformatter.com")!)
                    .font(.system(size: 12))
            }
        }
        .onChange(of: self.clocks.map(\.signature)) { _, _ in
            if let data = try? JSONEncoder().encode(self.clocks) {
                Store.shared.set(key: self.key, value: data)
            }
        }
    }
}

private struct ClockRowEditor: View {
    @Binding var clock: Clock_t
    let zones: [SettingsOption]
    let calendars: [SettingsOption]
    let canDelete: Bool
    let delete: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: self.$clock.enabled).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help(localizedString("Show in the menu bar widget"))
                TextField(localizedString("Name"), text: self.$clock.name).textFieldStyle(.roundedBorder)
                TextField(localizedString("Format"), text: self.$clock.format).textFieldStyle(.roundedBorder).frame(width: 170)
                Button(action: self.delete) { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!self.canDelete)
            }
            HStack(spacing: 8) {
                Picker(localizedString("Time zone"), selection: self.$clock.tz) {
                    ForEach(self.zones, id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                }
                Picker(localizedString("Calendar"), selection: self.$clock.calendar) {
                    ForEach(self.calendars, id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                }
                .fixedSize()
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private extension Clock_t {
    // Everything the user can edit, to notice changes.
    var signature: String { "\(self.id)|\(self.enabled)|\(self.name)|\(self.format)|\(self.tz)|\(self.calendar)" }
}
