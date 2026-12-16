import Cocoa
import SwiftUI
import Kit

internal let memoryPressureLevels: [KeyValue_t] = [
    KeyValue_t(key: "warning", value: "Warning", additional: DispatchSource.MemoryPressureEvent.warning),
    KeyValue_t(key: "critical", value: "Critical", additional: DispatchSource.MemoryPressureEvent.critical)
]

class Notifications: NotificationsWrapper {
    private let totalID = "total"
    private let freeID = "free"
    private let pressureID = "pressure"
    private let swapID = "swap"
    
    private var swapUnitKey: String { "\(self.module)_notifications_swap_unit" }
    
    public init(_ module: ModuleType) {
        super.init(module, [self.totalID, self.freeID, self.pressureID, self.swapID])
        self.setContent(VStack(spacing: Constants.Settings.margin) {
            SettingsSection {
                self.thresholdRow("Usage", self.totalID)
                self.thresholdRow("Free memory (less than)", self.freeID)
            }
            SettingsSection {
                SettingsSwitchedPicker("Memory pressure", stateKey: self.stateKey(self.pressureID), valueKey: self.valueKey(self.pressureID),
                                       defaultValue: "warning", options: .list(memoryPressureLevels))
            }
            SettingsSection {
                SettingsThreshold("Swap size", stateKey: self.stateKey(self.swapID), valueKey: self.valueKey(self.swapID),
                                  defaultValue: 1, range: 1...1023, unitKey: self.swapUnitKey,
                                  units: .list(SizeUnit.allCases), defaultUnit: SizeUnit.GB.key)
            }
        })
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func loadCallback(_ value: RAM_Usage) {
        let title = localizedString("RAM utilization threshold")
        
        if let threshold = self.threshold(self.totalID) {
            self.checkDouble(id: self.totalID, value: value.usage, threshold: threshold, title: title,
                             subtitle: localizedString("RAM utilization is", "\(Int(value.usage * 100))%"))
        }
        if let threshold = self.threshold(self.freeID) {
            let free = value.free / value.total
            self.checkDouble(id: self.freeID, value: free, threshold: threshold, title: title,
                             subtitle: localizedString("Free RAM is", "\(Int(free * 100))%"), less: true)
        }
        if Store.shared.bool(key: self.stateKey(self.pressureID), defaultValue: false),
           let level = memoryPressureLevels.first(where: { $0.key == Store.shared.string(key: self.valueKey(self.pressureID), defaultValue: "warning") }),
           let event = level.additional as? DispatchSource.MemoryPressureEvent {
            self.checkDouble(id: self.pressureID, value: Double(value.pressure.level), threshold: Double(event.rawValue), title: title,
                             subtitle: "\(localizedString("Memory pressure")): \(localizedString(level.value))")
        }
        if Store.shared.bool(key: self.stateKey(self.swapID), defaultValue: false) {
            let unit = SizeUnit.fromString(Store.shared.string(key: self.swapUnitKey, defaultValue: SizeUnit.GB.key))
            let swap = Units(bytes: Int64(value.swap.used))
            self.checkDouble(id: self.swapID, value: swap.toUnit(unit), threshold: Double(Store.shared.int(key: self.valueKey(self.swapID), defaultValue: 1)),
                             title: title, subtitle: "\(localizedString("Swap size")): \(swap.getReadableMemory())")
        }
    }
}
