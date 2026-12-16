import Cocoa
import Kit
import Synchronization
import SystemConfiguration
import CoreWLAN
import CoreLocation

// swiftlint:disable control_statement
nonisolated extension CWPHYMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .mode11a:  return "802.11a"
        case .mode11ac: return "802.11ac"
        case .mode11b:  return "802.11b"
        case .mode11g:  return "802.11g"
        case .mode11n:  return "802.11n"
        case .mode11ax: return "802.11ax"
        case .mode11be: return "802.11be"
        case .modeNone: return "none"
        @unknown default: return "unknown"
        }
    }
}

nonisolated extension CWInterfaceMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .hostAP:       return "AP"
        case .IBSS:         return "Adhoc"
        case .station:      return "Station"
        case .none:         return "none"
        @unknown default:   return "unknown"
        }
    }
}

nonisolated extension CWSecurity: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .none:               return "none"
        case .WEP:                return "WEP"
        case .wpaPersonal:        return "WPA Personal"
        case .wpaPersonalMixed:   return "WPA Personal Mixed"
        case .wpa2Personal:       return "WPA2 Personal"
        case .personal:           return "Personal"
        case .dynamicWEP:         return "Dynamic WEP"
        case .wpaEnterprise:      return "WPA Enterprise"
        case .wpaEnterpriseMixed: return "WPA Enterprise Mixed"
        case .wpa2Enterprise:     return "WPA2 Enterprise"
        case .enterprise:         return "Enterprise"
        case .unknown:            return "unknown"
        case .wpa3Personal:       return "WPA3 Personal"
        case .wpa3Enterprise:     return "WPA3 Enterprise"
        case .wpa3Transition:     return "WPA3 Transition"
        default:                  return "unknown"
        }
    }
}

nonisolated extension CWChannelBand: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .band2GHz:     return "2 GHz"
        case .band5GHz:     return "5 GHz"
        case .band6GHz:     return "6 GHz"
        case .bandUnknown:  return "unknown"
        @unknown default:   return "unknown"
        }
    }
}

nonisolated extension CWChannelWidth: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .width20MHz:   return "20 MHz"
        case .width40MHz:   return "40 MHz"
        case .width80MHz:   return "80 MHz"
        case .width160MHz:  return "160 MHz"
        case .widthUnknown: return "unknown"
        @unknown default:   return "unknown"
        }
    }
}
// swiftlint:enable control_statement

nonisolated extension CWChannel {
    override public var description: String {
        return "\(self.channelNumber) (\(self.channelBand), \(self.channelWidth))"
    }
}

// Bandwidth, totals and details of the selected interface. read() runs on the reader's queue;
// interface details are refreshed on `detailsQueue`, Wi-Fi and reachability events arrive on their
// own queues, and location authorization on the main thread.
nonisolated internal final class UsageReader: Reader<Network_Usage>, CWEventDelegate, CLLocationManagerDelegate, @unchecked Sendable {
    // @unchecked Sendable: mutable state is in `state`, except `locationManager` (main actor only).
    private struct State {
        // Between reads, `usage.bandwidth` holds the interface's byte counters from the last read
        // (0 = no baseline yet); the published value carries the change since then.
        var usage = Network_Usage()
        var lastInterfaceID = ""
        var lastDetailsReadTS: Date = .distantPast
        var detailsInProgress = false
        var listeningForWifiEvents = false
        var lastTotalsSave = Date()
        var lastRead: TimeInterval?
        var primaryInterface: (generation: UInt64, name: String)?
    }
    private let state = Mutex(State())
    private let reachability = Reachability(start: true)

    private var usage: Network_Usage {
        self.state.withLock { $0.usage }
    }

    private let virtualInterfacePrefixes = ["utun", "ipsec", "ppp", "tun", "tap", "gif", "stf", "wg"]
    
    // Looked up again only after the network path changes: finding it takes several round trips to
    // configd (more with VPN interfaces), and it was being done several times a second.
    private var primaryInterface: String {
        let generation = self.reachability.generation
        if let cached = self.state.withLock({ $0.primaryInterface }), cached.generation == generation {
            return cached.name
        }
        let name = self.lookUpPrimaryInterface()
        self.state.withLock { $0.primaryInterface = (generation, name) }
        return name
    }

    private func lookUpPrimaryInterface() -> String {
        guard let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString), let name = global["PrimaryInterface"] as? String else {
            return ""
        }
        if self.isVirtualInterface(name), let physical = self.physicalInterface() {
            return physical
        }
        return name
    }
    
    private var interfaceID: String {
        get { Store.shared.string(key: "Network_interface", defaultValue: self.primaryInterface) }
        set { Store.shared.set(key: "Network_interface", value: newValue) }
    }
private func isVirtualInterface(_ name: String) -> Bool {
        return self.virtualInterfacePrefixes.contains(where: { name.hasPrefix($0) })
    }
    
    private func physicalInterface() -> String? {
        if let setup = SCDynamicStoreCopyValue(nil, "Setup:/Network/Global/IPv4" as CFString), let order = setup["ServiceOrder"] as? [String] {
            for serviceID in order {
                guard let service = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(serviceID)/IPv4" as CFString) as? [String: Any],
                      service["Router"] != nil, let name = service["InterfaceName"] as? String, !self.isVirtualInterface(name) else {
                    continue
                }
                return name
            }
        }
        
        var interfaceAddresses: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&interfaceAddresses) == 0 else { return nil }
        defer { freeifaddrs(interfaceAddresses) }
        
        var pointer = interfaceAddresses
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let name = String(cString: current.pointee.ifa_name)
            if !self.isVirtualInterface(name) {
                return name
            }
        }
        
        return nil
    }
    
    private var reader: String {
        get { Store.shared.string(key: "Network_reader", defaultValue: "interface") }
    }
    
    private var vpnConnection: Bool {
        if let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any], let scopes = settings["__SCOPED__"] as? [String: Any] {
            return scopes.keys.contains(where: { $0.contains("tap") || $0.contains("tun") || $0.contains("ppp") || $0.contains("ipsec") })
        }
        return false
    }
    
    private var VPNMode: Bool {
        get { Store.shared.bool(key: "Network_VPNMode", defaultValue: false) }
    }
    
    private var usageResetInterval: AppUpdateInterval? {
        AppUpdateInterval(rawValue: Store.shared.string(key: "Network_usageReset", defaultValue: AppUpdateInterval.never.rawValue))
    }
    private var nextUsageResetDate: Date? {
        get {
            let ts = Store.shared.int(key: "Network_usageReset_next", defaultValue: 0)
            return ts == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(ts))
        }
        set {
            if let newValue {
                Store.shared.set(key: "Network_usageReset_next", value: Int(newValue.timeIntervalSince1970))
            } else {
                Store.shared.remove("Network_usageReset_next")
            }
        }
    }
    
    private let wifiClient = CWWiFiClient.shared()
    @MainActor private var locationManager: CLLocationManager?
    private let detailsQueue = DispatchQueue(label: "net.breatheoften.macstats.NetworkDetailsReader")

    public override func setup() {
        // Every 2 s at rest, every second while the popup or settings show it (see the CPU module's
        // LoadReader); the speed is per second whatever the interval.
        self.defaultInterval = 2
        self.fastWhileViewed = true
        self.reachability.reachable = { [weak self] in
            guard let self else { return }
            if self.active {
                self.getDetails()
                self.getWiFiDetails()
            }
        }
        self.reachability.unreachable = { [weak self] in
            guard let self else { return }
            if self.active {
                self.callback(self.state.withLock { state in
                    state.usage.reset()
                    return state.usage
                })
            }
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.resetTotalNetworkUsage), name: .resetTotalNetworkUsage, object: nil)
        
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            if self.active {
                self.getDetails()
            }
        }
        
        // Keep the saved totals; the saved rate is long out of date.
        if var usage = self.value {
            usage.bandwidth = Bandwidth()
            self.value = usage
            self.state.withLock { $0.usage = usage }
        }
        
        self.checkUsageReset()
    }
    
    public override func terminate() {
        self.resetWiFiDetails()
        self.reachability.stop()
        self.reachability.reachable = {}
        self.reachability.unreachable = {}
        self.stopListeningForWifiEvents()
        self.wifiClient.delegate = nil
    }
    
    public override func start() {
        self.state.withLock { $0.usage.wifiLocationAuthorization = nil }
        super.start()
        self.wifiClient.delegate = self
        self.startListeningForWifiEvents()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.observeWiFiLocationAuthorization()
            }
        }
    }
    
    public override func stop() {
        super.stop()
        self.resetWiFiDetails()
        self.stopListeningForWifiEvents()
        self.wifiClient.delegate = nil
    }
    
    public override func read() {
        self.checkUsageReset()
        
        let interfaceID = self.interfaceID
        self.state.withLock { state in
            guard state.lastInterfaceID != interfaceID else { return }
            state.lastInterfaceID = interfaceID
            state.usage.wifiDetails.reset()
            state.usage.bandwidth = Bandwidth()
            state.lastDetailsReadTS = .distantPast
        }
        
        self.requestDetails()
        
        let current: Bandwidth
        if self.reader == "interface" {
            current = self.readInterfaceBandwidth()
        } else {
            self.readInterfaceStatus()
            current = self.readProcessBandwidth()
        }
        let reachable = self.reachability.isReachable
        let halve = self.vpnConnection && self.VPNMode
        let now = ProcessInfo.processInfo.systemUptime
        
        let (value, save) = self.state.withLock { state -> (Network_Usage, Bool) in
            // Whole seconds since the last read (1 at a 1 s interval, 2 at 2 s, more after a
            // pause): the change is shown per second.
            let interval = max(1, (state.lastRead.map { now - $0 } ?? 1).rounded())
            state.lastRead = now
            let previous = state.usage.bandwidth
            var change = Bandwidth(
                upload: previous.upload == 0 ? 0 : max(current.upload - previous.upload, 0),
                download: previous.download == 0 ? 0 : max(current.download - previous.download, 0)
            )
            // Drop one-off counter jumps (e.g. on reconnect) beyond what the link can deliver.
            let maxChange: Int64 = {
                if let rate = state.usage.interface?.transmitRate, rate > 0 {
                    return Int64(rate * 1_000_000 / 8 * 1.5 * interval) // 50% over the negotiated link rate
                }
                return Int64(12_500_000_000 * interval) // 100 Gbps when the link rate is unknown
            }()
            if change.upload > maxChange { change.upload = 0 }
            if change.download > maxChange { change.download = 0 }
            
            state.usage.total.upload += change.upload
            state.usage.total.download += change.download
            state.usage.status = reachable
            
            change.upload = Int64(Double(change.upload) / interval)
            change.download = Int64(Double(change.download) / interval)
            if halve {
                change.upload /= 2
                change.download /= 2
            }
            var value = state.usage
            value.bandwidth = change
            state.usage.bandwidth = current
            
            // Totals survive restarts; write them now and then so a crash loses at most a few minutes.
            let save = Date().timeIntervalSince(state.lastTotalsSave) >= 300
            if save { state.lastTotalsSave = Date() }
            return (value, save)
        }
        if save { self.save(value) }
        self.callback(value)
    }
    
    private func readInterfaceBandwidth() -> Bandwidth {
        self.readInterfaceStatus()
        return self.getBytesInfo() ?? Bandwidth()
    }
    
    // The selected interface's state and addresses. getifaddrs lists the interface once per address;
    // the link rate (an XPC call to airportd on Wi-Fi) is read once, from its link-layer entry.
    private func readInterfaceStatus() {
        let interfaceID = self.interfaceID
        var interfaceAddresses: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&interfaceAddresses) == 0 else { return }
        defer { freeifaddrs(interfaceAddresses) }
        
        var pointer = interfaceAddresses
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard strcmp(current.pointee.ifa_name, interfaceID) == 0 else { continue }
            if let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) {
                self.updateLinkInfo(current, interfaceID: interfaceID)
            } else {
                self.getLocalIP(current)
            }
        }
    }
    
    private func updateLinkInfo(_ pointer: UnsafeMutablePointer<ifaddrs>, interfaceID: String) {
        let status = (pointer.pointee.ifa_flags & UInt32(IFF_UP)) != 0
        var transmitRate: Double
        
        if let wifiInterface = CWWiFiClient.shared().interface(withName: interfaceID) {
            transmitRate = wifiInterface.transmitRate()
        } else {
            transmitRate = 0
            if let raw = pointer.pointee.ifa_data {
                let baud = UInt64(raw.assumingMemoryBound(to: if_data.self).pointee.ifi_baudrate)
                if baud > 0 && baud < UInt32.max {
                    transmitRate = Double(baud) / 1_000_000.0
                }
            }
            if transmitRate == 0 {
                transmitRate = self.readEthernetTransmitRate(interfaceID) ?? 0
            }
        }
        
        self.state.withLock { state in
            guard state.usage.interface?.BSDName == interfaceID else { return }
            state.usage.interface?.status = status
            state.usage.interface?.transmitRate = transmitRate
        }
    }
    
    private func readEthernetTransmitRate(_ interfaceID: String) -> Double? {
        for interface in SCNetworkInterfaceCopyAll() as NSArray {
            let interface = interface as! SCNetworkInterface
            guard let name = SCNetworkInterfaceGetBSDName(interface), name as String == interfaceID,
                  SCNetworkInterfaceGetInterfaceType(interface) == kSCNetworkInterfaceTypeEthernet else {
                continue
            }
            
            var active: Unmanaged<CFDictionary>?
            guard SCNetworkInterfaceCopyMediaOptions(interface, nil, &active, nil, false),
                  let media = active?.takeRetainedValue() as? [String: Any],
                  let subType = media[kSCPropNetEthernetMediaSubType as String] as? String else {
                return nil
            }
            
            return self.ethernetTransmitRate(from: subType)
        }
        
        return nil
    }
    
    // Total bytes moved by all processes, from the helper's per-process counters. The caller
    // turns successive totals into a rate.
    private func readProcessBandwidth() -> Bandwidth {
        guard let stats = PrivilegedHelper.shared.networkStats() else { return Bandwidth() }
        let received = stats.reduce(UInt64(0)) { $0 &+ $1.received }
        let sent = stats.reduce(UInt64(0)) { $0 &+ $1.sent }
        return Bandwidth(upload: Int64(clamping: sent), download: Int64(clamping: received))
    }
    
    private func requestDetails() {
        guard !self.interfaceID.isEmpty else { return }
        let due = self.state.withLock { state -> Bool in
            guard !state.detailsInProgress, Date().timeIntervalSince(state.lastDetailsReadTS) >= 15 else { return false }
            state.detailsInProgress = true
            return true
        }
        guard due else { return }
        self.detailsQueue.async { [weak self] in
            guard let self else { return }
            self.getDetails()
            self.state.withLock { $0.detailsInProgress = false }
        }
    }
    
    // Name, hardware address, type and DNS servers of the selected interface (at most every 15 s).
    public func getDetails() {
        let interfaceID = self.interfaceID
        guard !interfaceID.isEmpty,
              self.state.withLock({ Date().timeIntervalSince($0.lastDetailsReadTS) >= 15 }) else { return }
        
        var found: (displayName: String, address: String, type: Network_t)?
        for case let interface as SCNetworkInterface in SCNetworkInterfaceCopyAll() as NSArray {
            guard let bsdName = SCNetworkInterfaceGetBSDName(interface), bsdName as String == interfaceID,
                  let type = SCNetworkInterfaceGetInterfaceType(interface),
                  let displayName = SCNetworkInterfaceGetLocalizedDisplayName(interface),
                  let address = SCNetworkInterfaceGetHardwareAddressString(interface) else { continue }
            let kind: Network_t
            switch type {
            case kSCNetworkInterfaceTypeEthernet: kind = .ethernet
            case kSCNetworkInterfaceTypeIEEE80211, kSCNetworkInterfaceTypeWWAN: kind = .wifi
            case kSCNetworkInterfaceTypeBluetooth: kind = .bluetooth
            default: kind = .other
            }
            found = (displayName as String, address as String, kind)
        }
        
        var dns: [String]?
        if let prefs = SCPreferencesCreate(nil, "macmon" as CFString, nil), let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] {
            for service in services {
                if let interface = SCNetworkServiceGetInterface(service), let name = SCNetworkInterfaceGetBSDName(interface), name as String == interfaceID,
                   let serviceID = SCNetworkServiceGetServiceID(service),
                   let settings = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(serviceID)/DNS" as CFString) as? [String: Any] {
                    dns = settings["ServerAddresses"] as? [String] ?? []
                }
            }
        }
        
        let needsWiFiDetails = self.state.withLock { state -> Bool in
            state.lastDetailsReadTS = Date()
            if let dns { state.usage.dns = dns }
            guard let found else {
                state.usage.interface = nil
                state.usage.connectionType = nil
                state.usage.wifiDetails.reset()
                return false
            }
            if state.usage.interface?.BSDName != interfaceID {
                state.usage.interface = Network_interface(BSDName: interfaceID)
            }
            state.usage.interface?.displayName = found.displayName
            state.usage.interface?.address = found.address
            state.usage.connectionType = found.type
            if found.type != .wifi {
                state.usage.wifiDetails.reset()
            }
            if !UsageReader.isUsableSSID(state.usage.wifiDetails.ssid) {
                state.usage.wifiDetails.ssid = nil
            }
            return found.type == .wifi && state.usage.wifiDetails.ssid == nil
        }
        if needsWiFiDetails {
            self.getWiFiDetails()
        }
    }
    
    private func getWiFiDetails() {
        let usage = self.usage
        guard usage.connectionType == .wifi, let interface = CWWiFiClient.shared().interface(withName: self.interfaceID) else { return }
        
        // The network's name needs location access.
        let authorized = usage.wifiLocationAuthorization == .authorized
        let ssid = authorized ? interface.ssid().flatMap { UsageReader.isUsableSSID($0) ? $0 : nil } : nil
        let bssid = authorized ? interface.bssid() : nil
        let countryCode = interface.countryCode()
        let rssi = interface.rssiValue()
        let noise = interface.noiseMeasurement()
        let standard = interface.activePHYMode().description
        let mode = interface.interfaceMode().description
        let security = interface.security().description
        let channel = interface.wlanChannel().map {
            (description: $0.description, band: $0.channelBand.description, width: $0.channelWidth.description, number: $0.channelNumber.description)
        }
        
        self.state.withLock { state in
            var wifi = state.usage.wifiDetails
            if authorized {
                if let ssid {
                    if ssid != wifi.ssid { wifi.reset() }
                    wifi.ssid = ssid
                }
                if let bssid { wifi.bssid = bssid }
            } else {
                wifi.ssid = nil
                wifi.bssid = nil
            }
            if let countryCode { wifi.countryCode = countryCode }
            wifi.RSSI = rssi
            wifi.noise = noise
            wifi.standard = standard
            wifi.mode = mode
            wifi.security = security
            if let channel {
                wifi.channel = channel.description
                wifi.channelBand = channel.band
                wifi.channelWidth = channel.width
                wifi.channelNumber = channel.number
            }
            state.usage.wifiDetails = wifi
        }
    }
    
    @MainActor private func observeWiFiLocationAuthorization() {
        if self.locationManager == nil {
            let manager = CLLocationManager()
            self.locationManager = manager
            manager.delegate = self
        }
        if let manager = self.locationManager {
            self.locationManagerDidChangeAuthorization(manager)
        }
    }
    
    public func requestWiFiLocationAuthorization() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.active,
                      self.wifiClient.interfaces()?.contains(where: { $0.interfaceName == self.interfaceID }) == true else { return }
                self.observeWiFiLocationAuthorization()
                guard let manager = self.locationManager else { return }
                switch manager.authorizationStatus {
                case .notDetermined:
                    manager.requestWhenInUseAuthorization()
                case .denied, .restricted:
                    self.openWiFiLocationSettings()
                default:
                    break
                }
            }
        }
    }
    
    private func openWiFiLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorization: WiFiLocationAuthorization
        switch manager.authorizationStatus {
        case .notDetermined: authorization = .notDetermined
        case .authorizedAlways, .authorizedWhenInUse: authorization = .authorized
        default: authorization = .denied
        }
        self.detailsQueue.async { [weak self] in
            guard let self, self.active else { return }
            let changed = self.state.withLock { state -> Bool in
                guard state.usage.wifiLocationAuthorization != authorization else { return false }
                state.usage.wifiLocationAuthorization = authorization
                return true
            }
            guard changed else { return }
            self.resetWiFiDetails()
            self.getWiFiDetails()
            // Show the new Wi-Fi details now; the rate comes with the next read.
            var usage = self.usage
            usage.bandwidth = Bandwidth()
            self.callback(usage)
        }
    }
    
    private func resetWiFiDetails() {
        self.state.withLock { $0.usage.wifiDetails.reset() }
    }
    
    private func getLocalIP(_ pointer: UnsafeMutablePointer<ifaddrs>) {
        guard let ifaAddr = pointer.pointee.ifa_addr else { return }
        let family = ifaAddr.pointee.sa_family
        guard family == UInt8(AF_INET) || family == UInt8(AF_INET6) else { return }
        
        var ip = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(ifaAddr, socklen_t(ifaAddr.pointee.sa_len), &ip, socklen_t(ip.count), nil, socklen_t(0), NI_NUMERICHOST) == 0 else { return }
        
        let ipStr = String(decoding: ip.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !ipStr.isEmpty else { return }
        self.state.withLock { state in
            if family == UInt8(AF_INET) {
                state.usage.laddr.v4 = ipStr
            } else {
                state.usage.laddr.v6 = ipStr
            }
        }
    }
    
    private func getBytesInfo() -> Bandwidth? {
        let index = if_nametoindex(self.interfaceID)
        guard index != 0 else { return nil }
        
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var size: size_t = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= size {
            var header = if_msghdr()
            buffer.withUnsafeBytes { src in
                _ = memcpy(&header, src.baseAddress?.advanced(by: offset), MemoryLayout<if_msghdr>.size)
            }
            guard header.ifm_msglen > 0 else { return nil }
            
            if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                var header2 = if_msghdr2()
                buffer.withUnsafeBytes { src in
                    _ = memcpy(&header2, src.baseAddress?.advanced(by: offset), MemoryLayout<if_msghdr2>.size)
                }
                if UInt32(header2.ifm_index) == index {
                    return Bandwidth(
                        upload: Int64(clamping: header2.ifm_data.ifi_obytes),
                        download: Int64(clamping: header2.ifm_data.ifi_ibytes)
                    )
                }
            }
            
            offset += Int(header.ifm_msglen)
        }
        
        return nil
    }
    
    private func nextUsageReset(after date: Date) -> Date? {
        let cal = Calendar.current
        switch self.usageResetInterval {
        case .oncePerDay:
            return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: date))
        case .oncePerWeek:
            guard let start = cal.dateInterval(of: .weekOfYear, for: date)?.start else { return nil }
            return cal.date(byAdding: .weekOfYear, value: 1, to: start)
        case .oncePerMonth:
            guard let start = cal.dateInterval(of: .month, for: date)?.start else { return nil }
            return cal.date(byAdding: .month, value: 1, to: start)
        default:
            return nil
        }
    }
    
    private func checkUsageReset() {
        switch self.usageResetInterval {
        case .oncePerDay, .oncePerWeek, .oncePerMonth: break
        default: return
        }
        
        guard let next = self.nextUsageResetDate else {
            self.nextUsageResetDate = self.nextUsageReset(after: Date())
            return
        }
        
        if Date().timeIntervalSinceReferenceDate >= next.timeIntervalSinceReferenceDate {
            self.resetTotalNetworkUsage()
        }
    }
    
    @objc func resetTotalNetworkUsage() {
        var saved = self.state.withLock { state in
            state.usage.total = Bandwidth()
            return state.usage
        }
        saved.bandwidth = Bandwidth() // holds raw counters between reads, not a rate
        self.save(saved)
        self.nextUsageResetDate = self.nextUsageReset(after: Date())
    }
    
    private func startListeningForWifiEvents() {
        self.state.withLock { state in
            guard !state.listeningForWifiEvents else { return }
            do {
                try self.wifiClient.startMonitoringEvent(with: .ssidDidChange)
                state.listeningForWifiEvents = true
            } catch let err as NSError {
                error("failed to start monitoring Wi-Fi events: \(err.localizedDescription)")
            }
        }
    }
    
    private func stopListeningForWifiEvents() {
        self.state.withLock { state in
            guard state.listeningForWifiEvents else { return }
            do {
                try self.wifiClient.stopMonitoringEvent(with: .ssidDidChange)
                state.listeningForWifiEvents = false
            } catch let err as NSError {
                error("failed to stop monitoring Wi-Fi events: \(err.localizedDescription)")
            }
        }
    }
    
    public func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        guard interfaceName == self.interfaceID else { return }
        self.resetWiFiDetails()
        self.getWiFiDetails()
    }
    
    private static func isUsableSSID(_ ssid: String?) -> Bool {
        guard let ssid else { return false }
        return !ssid.isEmpty && ssid != "<redacted>"
    }
    
    private func ethernetTransmitRate(from mediaSubType: String) -> Double? {
        let components = mediaSubType.lowercased().components(separatedBy: "base")
        guard components.count == 2, !components[1].isEmpty else { return nil }
        
        let gigabits = components[0].hasSuffix("g")
        let value = gigabits ? String(components[0].dropLast()) : components[0]
        guard let rate = Double(value), rate.isFinite, rate > 0 else { return nil }
        
        return rate * (gigabits ? 1_000 : 1)
    }
}

// Top processes by network traffic (bytes per second), from per-process counters kept by the
// privileged helper (NetworkStatistics, the source `nettop` uses; root sees every process). Recently
// active processes stay listed, ordered by when they last moved data.
nonisolated public final class ProcessReader: Reader<[Network_Process]>, @unchecked Sendable {
    private struct Baseline {
        var totals: [Int32: (received: UInt64, sent: UInt64)] = [:]
        var lastActive: [Int32: Date] = [:]
        var at: UInt64 = 0
    }
    
    private let title: String = "Network"
    // Guards the previous sample.
    private let baseline = Mutex(Baseline())
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }
    
    public override func setup() {
        self.popup = true
        self.preview = true
    }
    
    public override func pause() {
        super.pause()
        self.baseline.withLock { $0 = Baseline() }
    }
    
    public override func stop() {
        super.stop()
        self.baseline.withLock { $0 = Baseline() }
    }
    
    public override func read() {
        let limit = self.numberOfProcesses
        guard limit > 0 else { return }
        guard let stats = PrivilegedHelper.shared.networkStats() else {
            self.callback([])
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let date = Date()
        
        let processes: [Network_Process]? = self.baseline.withLock { baseline in
            defer {
                baseline.totals = Dictionary(stats.map { ($0.pid, ($0.received, $0.sent)) }, uniquingKeysWith: { first, _ in first })
                baseline.at = now
            }
            guard baseline.at > 0, now > baseline.at else { return nil }
            let elapsed = Double(now - baseline.at) / 1e9
            return stats.compactMap { process -> Network_Process? in
                guard let previous = baseline.totals[process.pid] else { return nil }
                let received = process.received >= previous.received ? process.received - previous.received : 0
                let sent = process.sent >= previous.sent ? process.sent - previous.sent : 0
                if received > 0 || sent > 0 {
                    baseline.lastActive[process.pid] = date
                }
                guard let active = baseline.lastActive[process.pid] else { return nil }
                return Network_Process(pid: Int(process.pid), name: process.name.isEmpty ? "\(process.pid)" : process.name,
                                       time: active, download: Int(Double(received) / elapsed), upload: Int(Double(sent) / elapsed))
            }
        }
        
        guard let processes else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.read() }
            return
        }
        self.callback(Array(processes.sorted {
            let (a, b) = (max($0.download, $0.upload), max($1.download, $1.upload))
            if a != b { return a > b }
            let (c, e) = (min($0.download, $0.upload), min($1.download, $1.upload))
            if c != e { return c > e }
            return $0.time > $1.time
        }.prefix(limit)))
    }
}

// Internet reachability and latency: an ICMP echo (or an HTTP HEAD request) to a host the user
// picks. Each check blocks this reader's background queue until the reply arrives or 5 s pass; the
// shared timer skips ticks while a check is still running, so checks never overlap.
nonisolated internal final class ConnectivityReader: Reader<Network_Connectivity>, @unchecked Sendable {
    // @unchecked Sendable: all mutable state is in `state`.
    public enum ConnectivityMode: String {
        case icmp
        case http
    }

    private struct State {
        var socket: Int32 = -1
        var host = ""
        var address: Data? // sockaddr_in
        var sequence: UInt16 = 0
        var previousLatency: Double?
        var jitter: Double?
    }

    private static let timeout: TimeInterval = 5
    private let state = Mutex(State())
    private let identifier = UInt16.random(in: 0..<UInt16.max)
    private let fingerprint = UUID()

    private var ICMPHost: String {
        Store.shared.string(key: "Network_ICMPHost", defaultValue: "1.1.1.1")
    }
    private var HTTPHost: String {
        Store.shared.string(key: "Network_HTTPHost", defaultValue: "https://google.com")
    }
    private var connectivityMode: ConnectivityMode {
        ConnectivityMode(rawValue: Store.shared.string(key: "Network_connectivityMode", defaultValue: "icmp")) ?? .icmp
    }

    override func setup() {
        self.setInterval(Store.shared.int(key: "Network_updateICMPInterval", defaultValue: 1))
    }

    override func stop() {
        super.stop()
        self.state.withLock { ConnectivityReader.close(&$0) }
    }

    override func terminate() {
        self.state.withLock { ConnectivityReader.close(&$0) }
    }

    deinit {
        self.state.withLock { ConnectivityReader.close(&$0) }
    }

    override func read() {
        let latency: Double?
        switch self.connectivityMode {
        case .http:
            latency = self.httpCheck()
        case .icmp:
            let host = self.ICMPHost
            guard !host.isEmpty else {
                self.state.withLock { ConnectivityReader.close(&$0) }
                return
            }
            latency = self.state.withLock { self.icmpCheck(host: host, &$0) }
        }

        let value = self.state.withLock { state -> Network_Connectivity in
            var value = Network_Connectivity(status: latency != nil)
            if let latency {
                if let previous = state.previousLatency {
                    let delta = abs(latency - previous)
                    state.jitter = state.jitter.map { $0 + (delta - $0) / 16 } ?? delta
                }
                state.previousLatency = latency
                value.latency = latency
            }
            value.jitter = state.jitter ?? 0
            return value
        }
        self.callback(value)
    }

    // Round-trip time in ms, or nil when the host didn't answer in time.
    private func httpCheck() -> Double? {
        let host = self.HTTPHost
        guard let url = URL(string: host.hasPrefix("http://") || host.hasPrefix("https://") ? host : "https://\(host)") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: ConnectivityReader.timeout)
        request.httpMethod = "HEAD"

        let reply = HTTPReply()
        let start = DispatchTime.now()
        URLSession.shared.dataTask(with: request) { _, response, error in
            let ok = error == nil && (response as? HTTPURLResponse).map { (200...399).contains($0.statusCode) } == true
            reply.finish(ok ? Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 : nil)
        }.resume()
        return reply.wait(ConnectivityReader.timeout + 1)
    }

    private func icmpCheck(host: String, _ state: inout State) -> Double? {
        if state.host != host || state.address == nil {
            state.host = host
            state.address = ConnectivityReader.resolve(host)
        }
        guard let address = state.address else { return nil }
        if state.socket < 0 {
            // A datagram ICMP socket needs no privileges.
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard fd >= 0 else {
                error("ICMP socket: \(String(cString: strerror(errno)))", log: self.log)
                return nil
            }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            state.socket = fd
        }
        let fd = state.socket
        state.sequence &+= 1
        let sequence = state.sequence
        let packet = self.echoRequest(sequence: sequence)

        let start = DispatchTime.now().uptimeNanoseconds
        let sent = packet.withUnsafeBytes { bytes in
            address.withUnsafeBytes { addr in
                sendto(fd, bytes.baseAddress, bytes.count, 0, addr.baseAddress?.assumingMemoryBound(to: sockaddr.self), socklen_t(addr.count))
            }
        }
        guard sent == packet.count else {
            ConnectivityReader.close(&state) // reopen next time (e.g. after the network changed)
            return nil
        }

        // Wait for our reply; replies to earlier, timed-out requests carry an older sequence number.
        let deadline = start + UInt64(ConnectivityReader.timeout * 1e9)
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32((deadline - now) / 1_000_000))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { return nil }
            if self.isEchoReply(buffer[0..<count], sequence: sequence) {
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            }
        }
    }

    // MARK: - ICMP

    private static let headerSize = 8

    private func echoRequest(sequence: UInt16) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0, UInt8(self.identifier >> 8), UInt8(self.identifier & 0xff), UInt8(sequence >> 8), UInt8(sequence & 0xff)]
        withUnsafeBytes(of: self.fingerprint.uuid) { packet.append(contentsOf: $0) }
        let checksum = ConnectivityReader.checksum(packet)
        packet[2] = UInt8(checksum >> 8)
        packet[3] = UInt8(checksum & 0xff)
        return packet
    }

    // Replies to datagram ICMP sockets arrive with their IPv4 header.
    private func isEchoReply(_ packet: ArraySlice<UInt8>, sequence: UInt16) -> Bool {
        let bytes = Array(packet)
        guard bytes.count >= 20, bytes[0] >> 4 == 4, bytes[9] == UInt8(IPPROTO_ICMP) else { return false }
        let offset = Int(bytes[0] & 0x0f) * 4
        let fingerprint = withUnsafeBytes(of: self.fingerprint.uuid) { Array($0) }
        guard bytes.count >= offset + ConnectivityReader.headerSize + fingerprint.count else { return false }
        let payload = offset + ConnectivityReader.headerSize
        return bytes[offset] == 0 && bytes[offset + 1] == 0 // echo reply
            && (UInt16(bytes[offset + 6]) << 8 | UInt16(bytes[offset + 7])) == sequence
            && Array(bytes[payload..<(payload + fingerprint.count)]) == fingerprint
    }

    // The Internet checksum (RFC 1071).
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        return ~UInt16(sum)
    }

    private static func resolve(_ host: String) -> Data? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        guard let address = first.pointee.ai_addr else { return nil }
        return Data(bytes: address, count: Int(first.pointee.ai_addrlen))
    }

    private static func close(_ state: inout State) {
        if state.socket >= 0 { Darwin.close(state.socket) }
        state.socket = -1
        state.address = nil
    }
}

// Hands an HTTP check's result from URLSession's queue to the waiting reader.
nonisolated private final class HTTPReply: Sendable {
    private let result = Mutex<Double??>(nil)
    private let done = DispatchSemaphore(value: 0)

    func finish(_ latency: Double?) {
        self.result.withLock { $0 = .some(latency) }
        self.done.signal()
    }

    func wait(_ timeout: TimeInterval) -> Double? {
        guard self.done.wait(timeout: .now() + timeout) == .success else { return nil }
        return self.result.withLock { $0 } ?? nil
    }
}
