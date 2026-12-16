import Cocoa
import SwiftUI
import Kit
import SystemConfiguration

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables. There is only one limitation: there must be a space between each variable.
<h3>Examples:</h3>
<ul>
<li>$addr.private - $status</li>
<li>$addr.private - $wifi.ssid - $status</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$addr.private</b>: <small>Private/local IP address.</small></li>
<li><b>$addr.privateV4</b>: <small>Private/local IPv4 address.</small></li>
<li><b>$addr.privateV6</b>: <small>Private/local IPv6 address.</small></li>
<li><b>$interface.displayName</b>: <small>Network interface name.</small></li>
<li><b>$interface.BSDName</b>: <small>BSD name of the network interface.</small></li>
<li><b>$interface.address</b>: <small>MAC address of the network interface.</small></li>
<li><b>$wifi.ssid</b>: <small>Wi-Fi network name.</small></li>
<li><b>$wifi.bssid</b>: <small>MAC address of the Wi-Fi access point (BSSID).</small></li>
<li><b>$wifi.RSSI</b>: <small>Signal strength of the Wi-Fi network (RSSI).</small></li>
<li><b>$wifi.noise</b>: <small>Noise level of the Wi-Fi network.</small></li>
<li><b>$wifi.transmitRate</b>: <small>Transmit rate (connection speed) of the Wi-Fi network.</small></li>
<li><b>$wifi.standard</b>: <small>Wi-Fi standard (e.g., 802.11a/b/g/n/ac).</small></li>
<li><b>$wifi.mode</b>: <small>Operating mode of the Wi-Fi (e.g., infrastructure, adhoc).</small></li>
<li><b>$wifi.security</b>: <small>Type of security used by the Wi-Fi network.</small></li>
<li><b>$wifi.channel</b>: <small>Wi-Fi channel being used.</small></li>
<li><b>$wifi.channelBand</b>: <small>Frequency band of the Wi-Fi channel (e.g., 2.4 GHz, 5 GHz).</small></li>
<li><b>$wifi.channelWidth</b>: <small>Channel width used in MHz.</small></li>
<li><b>$wifi.channelNumber</b>: <small>Channel number used by the Wi-Fi network.</small></li>
<li><b>$status</b>: <small>Status of the network connection. "UP" if active, "DOWN" if inactive.</small></li>
<li><b>$upload.total</b>: <small>Total amount of data uploaded over the connection.</small></li>
<li><b>$upload</b>: <small>Current upload bandwidth used.</small></li>
<li><b>$download.total</b>: <small>Total amount of data downloaded over the connection.</small></li>
<li><b>$download</b>: <small>Current download bandwidth used.</small></li>
<li><b>$type</b>: <small>Type of network connection (e.g., Ethernet, Wi-Fi, Cellular).</small></li>
<li><b>$icmp.status</b>: <small>ICMP status.</small></li>
<li><b>$icmp.latency</b>: <small>ICMP latency.</small></li>
</ul>
"""

internal class Settings: SwiftUISettings {
    private let title: String
    private let textWidgetHelpPanel: HelpHUD = HelpHUD(textWidgetHelp)
    
    public var callback: (() -> Void) = {}
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    public var usageResetCallback: (() -> Void) = {}
    public var connectivityHostCallback: ((_ newState: Bool) -> Void) = { _ in }
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setUsageInterval: ((_ value: Int) -> Void) = {_ in }
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        super.init()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func makeView(widgets: [widget_t]) -> AnyView {
        AnyView(NetworkSettingsView(title: self.title, widgets: widgets, help: self.textWidgetHelpPanel, settings: self))
    }
}

private struct NetworkSettingsView: View {
    let title: String
    let widgets: [widget_t]
    let help: HelpHUD
    weak var settings: Settings?
    
    @State private var reader: String
    @State private var connectivityMode: String
    @State private var thresholdOn: Bool
    @State private var threshold: Int
    @State private var thresholdUnit: String
    
    private let interfaces: [SettingsOption]
    private let vpnConnection: Bool
    
    init(title: String, widgets: [widget_t], help: HelpHUD, settings: Settings) {
        self.title = title
        self.widgets = widgets
        self.help = help
        self.settings = settings
        self._reader = State(initialValue: Store.shared.string(key: "\(title)_reader", defaultValue: "interface"))
        self._connectivityMode = State(initialValue: Store.shared.string(key: "\(title)_connectivityMode", defaultValue: "icmp"))
        self._thresholdOn = State(initialValue: Store.shared.bool(key: "\(title)_widgetActivationThresholdState", defaultValue: false))
        self._threshold = State(initialValue: max(1, Store.shared.int(key: "\(title)_widgetActivationThreshold", defaultValue: 1)))
        self._thresholdUnit = State(initialValue: Store.shared.string(key: "\(title)_widgetActivationThresholdSize", defaultValue: SizeUnit.MB.key))
        
        var interfaces = [SettingsOption("autodetection", "Autodetection")]
        for case let interface as SCNetworkInterface in SCNetworkInterfaceCopyAll() as NSArray {
            if let bsdName = SCNetworkInterfaceGetBSDName(interface), let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) {
                interfaces.append(SettingsOption(bsdName as String, "\(name) (\(bsdName))"))
            }
        }
        self.interfaces = interfaces
        if let proxies = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any], let scopes = proxies["__SCOPED__"] as? [String: Any] {
            self.vpnConnection = scopes.keys.contains { $0.contains("tap") || $0.contains("tun") || $0.contains("ppp") || $0.contains("ipsec") }
        } else {
            self.vpnConnection = false
        }
    }
    
    var body: some View {
        VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                SettingsIntPicker("Update interval", key: "\(self.title)_updateInterval", defaultValue: 2,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setUsageInterval($0) }
                SettingsIntPicker("Number of top processes", key: "\(self.title)_processes", defaultValue: 8,
                                  options: .numbers(NumbersOfProcesses)) { _ in self.settings?.callbackWhenUpdateNumberOfProcesses() }
            }
            SettingsSection("Bandwidth") {
                SettingsRow("Reader type") {
                    Picker("", selection: self.$reader) {
                        ForEach(SettingsOption.list(NetworkReaders), id: \.key) { Text(localizedString($0.title)).tag($0.key) }
                    }
                    .labelsHidden().fixedSize()
                }
                if self.reader == "interface" {
                    // Autodetection is the absence of a stored interface.
                    SettingsPicker("Network interface", key: "\(self.title)_interface", defaultValue: "autodetection", options: self.interfaces) {
                        if Store.shared.string(key: "\(self.title)_interface", defaultValue: "") == "autodetection" {
                            Store.shared.remove("\(self.title)_interface")
                        }
                        self.settings?.callback()
                    }
                }
                SettingsPicker("Base", key: "\(self.title)_base", defaultValue: "byte", options: .list(SpeedBase))
                SettingsPicker("Units", key: "\(self.title)_speedUnit", defaultValue: NetworkSpeedUnitAuto, options: .list(NetworkSpeedUnits))
                SettingsPicker("Reset data usage", key: "\(self.title)_usageReset", defaultValue: AppUpdateInterval.never.rawValue,
                               options: .list(AppUpdateIntervals.filter { $0.key != "Silent" })) {
                    Store.shared.remove("\(self.title)_usageReset_next")
                    self.settings?.usageResetCallback()
                }
                if self.vpnConnection {
                    SettingsToggle("VPN mode", key: "\(self.title)_VPNMode", defaultValue: false)
                }
            }
            SettingsSection {
                SettingsRow("Widget activation threshold") {
                    if self.thresholdOn {
                        Stepper(value: self.$threshold, in: 1...1023) {
                            TextField("", value: self.$threshold, format: .number).frame(width: 50).textFieldStyle(.roundedBorder)
                        }
                        Picker("", selection: self.$thresholdUnit) {
                            ForEach(SizeUnit.allCases, id: \.key) { Text($0.value).tag($0.key) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    Toggle("", isOn: self.$thresholdOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
            }
            SettingsSection("Connectivity check") {
                SettingsRow("Reader type") {
                    Picker("", selection: self.$connectivityMode) {
                        Text("ICMP").tag("icmp")
                        Text("HTTP").tag("http")
                    }
                    .labelsHidden().fixedSize()
                }
                let hostKey = self.connectivityMode == "http" ? "\(self.title)_HTTPHost" : "\(self.title)_ICMPHost"
                SettingsTextField("Connectivity host", key: hostKey,
                                  defaultValue: self.connectivityMode == "http" ? "https://google.com" : "1.1.1.1",
                                  placeholder: "Leave empty to disable the check") {
                    self.settings?.connectivityHostCallback(Store.shared.string(key: hostKey, defaultValue: "").isEmpty)
                }
                .id(hostKey)
                SettingsIntPicker("Update interval", key: "\(self.title)_updateICMPInterval", defaultValue: 1,
                                  options: .list(ReaderUpdateIntervals)) { self.settings?.setInterval($0) }
            }
            if self.widgets.contains(.text) {
                SettingsSection {
                    SettingsTextField("Text widget value", key: "\(self.title)_textWidgetValue", defaultValue: "$addr.private - $status",
                                      placeholder: "This will be visible in the text widget", help: self.help)
                }
            }
        }
        .onChange(of: self.reader) { _, value in
            Store.shared.set(key: "\(self.title)_reader", value: value)
            NotificationCenter.default.post(name: .resetTotalNetworkUsage, object: nil, userInfo: nil)
        }
        .onChange(of: self.connectivityMode) { _, value in
            Store.shared.set(key: "\(self.title)_connectivityMode", value: value)
        }
        .onChange(of: self.thresholdOn) { _, value in
            Store.shared.set(key: "\(self.title)_widgetActivationThresholdState", value: value)
        }
        .onChange(of: self.threshold) { _, value in
            Store.shared.set(key: "\(self.title)_widgetActivationThreshold", value: value)
        }
        .onChange(of: self.thresholdUnit) { _, value in
            Store.shared.set(key: "\(self.title)_widgetActivationThresholdSize", value: value)
        }
    }
}
