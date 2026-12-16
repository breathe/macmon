import Cocoa
import SwiftUI
import Kit

class Notifications: NotificationsWrapper {
    private let connectionID: String = "connection"
    private let interfaceID: String = "interface"
    private let localID: String = "localIP"
    private let wifiID: String = "wifi"
    
    
    private var connection: Bool?
    private var connectionCount: Int = 0
    private var interface: String?
    private var localIP: String?
    private var wifi: String?
    
    private var localIPCount: Int = 0
    private var localIPThreshold: Int = 3
    
    private var interfaceInit: Bool = false
    private var localIPInit: Bool = false
    private var wifiInit: Bool = false
    
    public init(_ module: ModuleType) {
        super.init(module, [self.connectionID, self.interfaceID, self.localID, self.wifiID])
        self.setContent(SettingsSection {
            // The number is how many checks in a row must agree before notifying.
            SettingsThreshold("Status", stateKey: self.stateKey(self.connectionID), valueKey: "\(self.module)_notifications_connection_threshold",
                              defaultValue: 2, range: 1...9, suffix: nil)
            SettingsToggle("Network interface", key: self.stateKey(self.interfaceID), defaultValue: false)
            SettingsToggle("Local IP", key: self.stateKey(self.localID), defaultValue: false)
            SettingsToggle("WiFi network", key: self.stateKey(self.wifiID), defaultValue: false)
        })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private var connectionState: Bool { Store.shared.bool(key: self.stateKey(self.connectionID), defaultValue: false) }
    private var connectionThreshold: Int { Store.shared.int(key: "\(self.module)_notifications_connection_threshold", defaultValue: 2) }
    private var interfaceState: Bool { Store.shared.bool(key: self.stateKey(self.interfaceID), defaultValue: false) }
    private var localIPState: Bool { Store.shared.bool(key: self.stateKey(self.localID), defaultValue: false) }
    private var wifiState: Bool { Store.shared.bool(key: self.stateKey(self.wifiID), defaultValue: false) }
    
    internal func usageCallback(_ value: Network_Usage) {
        if !self.interfaceInit {
            if let name = value.interface?.BSDName {
                self.interface = name
                self.interfaceInit = true
            }
        }
        if !self.localIPInit {
            if let ip = self.validLocalIP(value.laddr) {
                self.localIP = ip
                self.localIPInit = true
            }
        }
        if !self.wifiInit {
            if let ssid = value.wifiDetails.ssid {
                self.wifi = ssid
                self.wifiInit = true
            }
        }
        
        if self.interfaceState {
            if let name = value.interface?.BSDName, name != self.interface {
                self.newNotification(id: self.interfaceID, title: localizedString("Network interface changed"), subtitle: nil)
                self.interface = name
            }
        }
        
        if self.localIPState {
            let addr = self.validLocalIP(value.laddr)
            if let addr, addr != self.localIP {
                self.localIPCount += 1
                if self.localIPCount >= self.localIPThreshold {
                    var subtitle = localizedString("New IP", addr)
                    if let prev = self.localIP {
                        subtitle = localizedString("Previous IP", prev) + "\n" + subtitle
                    }
                    self.newNotification(id: self.localID, title: localizedString("Local IP changed"), subtitle: subtitle)
                    self.localIP = addr
                    self.localIPCount = 0
                }
            } else if addr == self.localIP {
                self.localIPCount = 0
            }
        }
        
        if self.wifiState {
            if let ssid = value.wifiDetails.ssid {
                if ssid != self.wifi {
                    self.newNotification(id: self.wifiID, title: localizedString("WiFi network changed"), subtitle: nil)
                }
                self.wifi = ssid
            }
        }
    }
    
    private func validLocalIP(_ addr: Network_addr) -> String? {
        if let v4 = addr.v4, !v4.isEmpty {
            return v4
        }
        if let v6 = addr.v6, !v6.isEmpty, !v6.hasPrefix("fe80::") {
            return v6
        }
        return nil
    }
    
    internal func connectivityCallback(_ value: Network_Connectivity) {
        guard self.connectionState else { return }
        
        if self.connection == nil {
            self.connection = value.status
            return
        }
        
        if self.connection != value.status {
            self.connectionCount += 1
        } else {
            self.connectionCount = 0
        }
        
        if self.connectionCount >= self.connectionThreshold {
            let title: String = value.status ? localizedString("Internet connection established") : localizedString("Internet connection lost")
            self.newNotification(id: self.connectionID, title: title, subtitle: nil)
            self.connection = value.status
            self.connectionCount = 0
        }
    }
}
