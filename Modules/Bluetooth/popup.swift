import Cocoa
import SwiftUI
import Kit

// MARK: - Model

@Observable
final class BluetoothPopupModel {
    var devices: [BLEDevice] = []
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model = BluetoothPopupModel()

    public init() {
        super.init(.bluetooth)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(BluetoothPopupView(model: self.model))
    }

    internal func batteryCallback(_ list: [BLEDevice]) {
        guard list != self.model.devices else { return }
        let resize = list.map(\.id) != self.model.devices.map(\.id)
            || list.map(\.batteryLevel.count) != self.model.devices.map(\.batteryLevel.count)
        self.model.devices = list
        if resize { self.contentSizeChanged() }
    }
}

// MARK: - View

struct BluetoothPopupView: View {
    let model: BluetoothPopupModel

    var body: some View {
        PopupContainer {
            if self.model.devices.isEmpty {
                Text("No Bluetooth devices are available")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 30)
            } else {
                PopupSection("Devices") {
                    VStack(spacing: 8) {
                        ForEach(self.model.devices, id: \.id) { device in
                            BluetoothDeviceRow(device: device)
                        }
                    }
                }
            }
        }
    }
}

private struct BluetoothDeviceRow: View {
    let device: BLEDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(self.device.isConnected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                Text(self.device.name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                if self.device.batteryLevel.isEmpty {
                    Text(self.device.isConnected ? "Connected" : "Not connected").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            ForEach(self.device.batteryLevel, id: \.key) { level in
                BluetoothBatteryRow(level: level, single: self.device.batteryLevel.count == 1)
            }
        }
    }
}

private struct BluetoothBatteryRow: View {
    let level: BLEBattery
    let single: Bool

    private var fraction: Double {
        min(max((Double(self.level.value) ?? 0) / 100, 0), 1)
    }

    private var label: String {
        switch self.level.key.lowercased() {
        case "battery", "batterypercent": return "Battery"
        case "case", "batterypercentcase": return "Case"
        case "left", "batterypercentleft": return "Left"
        case "right", "batterypercentright": return "Right"
        default: return self.level.key.capitalized
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(self.single ? "Battery" : self.label)
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(self.fraction <= 0.15 ? Color.red : Color.green).frame(width: geometry.size.width * self.fraction)
                }
            }
            .frame(height: 5)
            if self.level.charging == true {
                Image(systemName: "bolt.fill").foregroundStyle(.green).font(.system(size: 9))
            }
            Text("\(self.level.value)%").monospacedDigit().frame(minWidth: 34, alignment: .trailing)
        }
        .font(.system(size: 11))
        .padding(.leading, 13)
    }
}
