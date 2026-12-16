import XCTest
import Cocoa
import Kit
import CoreBluetooth

@testable import Bluetooth

class BluetoothTests: XCTestCase {
    private func device(address: String, name: String, vendorId: Int? = nil, productId: Int? = nil) -> BLEDevice {
        BLEDevice(address: address, name: name, uuid: nil, RSSI: 100, batteryLevel: [], isConnected: true, isPaired: true, vendorId: vendorId, productId: productId)
    }
    
    func testChargingKeyboardMatchesHIDAddress() {
        let keyboard = self.device(address: "90-9c-4a-b4-19-38", name: "AuM3 Keyboard")
        let accessory = bleDevice(name: "Magic Keyboard with Touch ID", address: "usb-keyboard", batteryLevel: [])
        let hid = bleDevice(name: accessory.name, address: keyboard.address, batteryLevel: [])
        
        XCTAssertEqual(DevicesReader.accessoryDeviceIndex(accessory, devices: [keyboard], hidDevices: [hid]), 0)
    }
    
    func testAddressMatchTakesPriorityOverName() {
        let first = self.device(address: "90-9c-4a-b4-19-38", name: "Keyboard")
        let second = self.device(address: "90-9c-4a-b4-19-39", name: "Keyboard")
        let accessory = bleDevice(name: "Keyboard", address: "90:9C:4A:B4:19:39", batteryLevel: [])
        
        XCTAssertEqual(DevicesReader.accessoryDeviceIndex(accessory, devices: [first, second], hidDevices: []), 1)
    }
    
    func testAmbiguousHIDNamesDoNotMergeKeyboards() {
        let first = self.device(address: "first", name: "First Keyboard")
        let second = self.device(address: "second", name: "Second Keyboard")
        let accessory = bleDevice(name: "Magic Keyboard", address: "usb-keyboard", batteryLevel: [])
        let hid = [
            bleDevice(name: accessory.name, address: first.address, batteryLevel: []),
            bleDevice(name: accessory.name, address: second.address, batteryLevel: [])
        ]
        
        XCTAssertNil(DevicesReader.accessoryDeviceIndex(accessory, devices: [first, second], hidDevices: hid))
        XCTAssertNil(DevicesReader.accessoryDeviceIndex(accessory, devices: [first], hidDevices: hid))
    }
    
    func testVendorAndProductMatchRequiresOneDevice() {
        let first = self.device(address: "first", name: "First Keyboard", vendorId: 1452, productId: 666)
        let second = self.device(address: "second", name: "Second Keyboard", vendorId: 1452, productId: 666)
        let accessory = bleDevice(name: "Magic Keyboard", address: "usb-keyboard", batteryLevel: [], vendorId: 1452, productId: 666)
        
        XCTAssertEqual(DevicesReader.accessoryDeviceIndex(accessory, devices: [first], hidDevices: []), 0)
        XCTAssertNil(DevicesReader.accessoryDeviceIndex(accessory, devices: [first, second], hidDevices: []))
    }
    
    func testAccessoryCannotReuseMatchedDevice() {
        let keyboard = self.device(address: "keyboard", name: "Keyboard", vendorId: 1452, productId: 666)
        let accessory = bleDevice(name: "Keyboard", address: keyboard.address, batteryLevel: [], vendorId: 1452, productId: 666)
        
        XCTAssertNil(DevicesReader.accessoryDeviceIndex(accessory, devices: [keyboard], hidDevices: [], excluding: [keyboard.address]))
    }
    
    func testSimilarNamesDoNotMergeDifferentDevices() {
        let keyboard = self.device(address: "keyboard", name: "Keyboard")
        let accessory = bleDevice(name: "Second Keyboard", address: "second", batteryLevel: [])
        
        XCTAssertNil(DevicesReader.accessoryDeviceIndex(accessory, devices: [keyboard], hidDevices: []))
    }
    
    func testDeviceReplacementAtSameCount() {
        let settings = Settings()
        let notifications = Notifications(.bluetooth)
        let transitions = [["bluetooth", "mouse"], ["usb", "mouse"], ["bluetooth", "mouse"], ["mouse"], [], ["usb"]]
        for addresses in transitions {
            let list = addresses.map({ self.device(address: $0, name: $0) })
            settings.setList(list)
            notifications.callback(list)
            XCTAssertEqual(settings.model.devices.map(\.id), addresses)
            XCTAssertEqual(notifications.model.devices.map(\.id), addresses)
        }
    }
    
    // Reads real devices; only checks that whatever is found is well formed.
    @MainActor
    func testReaderReadsDevices() {
        let got = expectation(description: "devices")
        var value: [BLEDevice]?
        var count = 0
        let reader = DevicesReader { list in
            guard let list else { return }
            count += 1
            if count == 2 { value = list; got.fulfill() }
        }
        reader.initStoreValues(title: "Bluetooth")
        reader.unlock()
        reader.start()
        wait(for: [got], timeout: 15)
        reader.stop()
        let devices = value ?? []
        print("Bluetooth (permission \(CBManager.authorization.rawValue)):", devices.map { "\($0.name) connected=\($0.isConnected) \($0.batteryLevel.map { "\($0.key) \($0.value)%" })" })
        XCTAssertTrue(devices.allSatisfy { $0.batteryLevel.allSatisfy { (0...100).contains(Int($0.value) ?? -1) } })
    }
    
    @MainActor
    func testPopupRenders() throws {
        let model = BluetoothPopupModel()
        model.devices = [
            BLEDevice(address: "a", name: "Magic Keyboard with Touch ID", uuid: nil, RSSI: 100, batteryLevel: [BLEBattery(key: "battery", value: "82")], isConnected: true, isPaired: true),
            BLEDevice(address: "b", name: "AirPods Pro", uuid: nil, RSSI: 100, batteryLevel: [
                BLEBattery(key: "case", value: "64", charging: true), BLEBattery(key: "left", value: "91"), BLEBattery(key: "right", value: "12")
            ], isConnected: true, isPaired: true),
            BLEDevice(address: "c", name: "Magic Mouse", uuid: nil, RSSI: 100, batteryLevel: [], isConnected: false, isPaired: true)
        ]
        try renderSnapshot(BluetoothPopupView(model: model), name: "bluetooth-popup")
    }
}
