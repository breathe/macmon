import Cocoa
import SwiftUI
import Kit

// MARK: - Model

// What the popup shows. Updated on every reading, even while the popup is closed, so the history
// chart is already filled when it opens.
@Observable
final class BatteryPopupModel {
    struct Sample {
        let date: Date
        let level: Double
        let power: Double
    }

    static let historyLength = 120 // 10 minutes at the default 5 s interval

    var usage: Battery_Usage?
    var samples: [Sample] = []
    var processes: [TopProcess] = []
    var processSlots: Int
    var shortTime: Bool

    init(processSlots: Int, shortTime: Bool) {
        self.processSlots = processSlots
        self.shortTime = shortTime
    }

    func update(_ usage: Battery_Usage, at date: Date = Date()) {
        self.usage = usage
        self.samples.append(Sample(date: date, level: min(max(usage.level, 0), 1), power: abs(usage.batteryPower)))
        if self.samples.count > BatteryPopupModel.historyLength {
            self.samples.removeFirst(self.samples.count - BatteryPopupModel.historyLength)
        }
    }

    var peakPower: Double {
        self.samples.reduce(0) { max($0, $1.power) }
    }

    // Charge level, and battery power relative to its peak in the window.
    var history: HistoryBuffer {
        let peak = self.peakPower
        var buffer = HistoryBuffer(capacity: BatteryPopupModel.historyLength)
        for sample in self.samples {
            buffer.append([sample.level, peak > 0 ? sample.power / peak : 0], at: sample.date)
        }
        return buffer
    }

    // Changes in these change which rows are shown, so the popup window needs resizing.
    var layoutSignature: [AnyHashable] {
        [self.usage == nil, self.usage?.isBatteryPowered, self.usage?.ups == nil, self.usage?.temperature == nil,
         self.usage?.available, self.processSlots]
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model: BatteryPopupModel

    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
    }
    private static func shortTime(_ title: String) -> Bool {
        Store.shared.string(key: "\(title)_timeFormat", defaultValue: "short") == "short"
    }

    public override init(_ module: ModuleType) {
        self.model = BatteryPopupModel(
            processSlots: Store.shared.int(key: "\(module.stringValue)_processes", defaultValue: 8),
            shortTime: Popup.shortTime(module.stringValue)
        )
        super.init(module)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeView() -> AnyView {
        AnyView(BatteryPopupView(model: self.model))
    }

    public func usageCallback(_ value: Battery_Usage) {
        self.model.shortTime = Popup.shortTime(self.title)
        self.changingLayout { self.model.update(value) }
    }

    public func processCallback(_ list: [TopProcess]) {
        self.model.processes = list
    }

    public func numberOfProcessesUpdated() {
        self.changingLayout { self.model.processSlots = self.numberOfProcesses }
    }

    private func changingLayout(_ update: () -> Void) {
        let before = self.model.layoutSignature
        update()
        if before != self.model.layoutSignature { self.contentSizeChanged() }
    }
}

// MARK: - View

struct BatteryPopupView: View {
    let model: BatteryPopupModel

    var body: some View {
        PopupContainer {
            if let usage = self.model.usage {
                let status = BatteryStatusText(usage)
                HStack(spacing: 4) {
                    if let symbol = status.symbol {
                        Image(systemName: symbol)
                    }
                    Text(status.text)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(status.color)
                HStack(alignment: .top, spacing: 0) {
                    PopupStat(caption: "charge") {
                        UsageRing(value: usage.level, segments: [(usage.level, status.color)], label: "Battery charge")
                    }
                    PopupStat(BatteryPopupView.watts(abs(usage.batteryPower)), caption: usage.isBatteryPowered ? "draw" : "battery power")
                    PopupStat(self.time(usage), caption: usage.isBatteryPowered ? "until empty" : "until full")
                }
            }

            PopupSection("History") {
                PopupHistoryChart(self.model.history, series: [
                    HistorySeries("charge", color: .green, filled: true),
                    HistorySeries("power", color: .orange, dashed: true)
                ], note: self.model.peakPower > 0 ? "peak \(BatteryPopupView.watts(self.model.peakPower))" : nil)
            }

            if let usage = self.model.usage {
                if usage.available != false {
                    PopupSection("Battery") {
                        VStack(spacing: 3) {
                            PopupDetailRow("Health", "\(usage.health)% · \(usage.maxCapacity) of \(usage.designedCapacity) mAh")
                            PopupDetailRow("Charge", "\(usage.currentCapacity) mAh")
                            PopupDetailRow("Cycles", "\(usage.cycles)")
                            if let value = usage.temperature {
                                PopupDetailRow("Temperature", temperature(value))
                            }
                            PopupDetailRow("Current", "\(usage.current) mA")
                            PopupDetailRow("Voltage", String(format: "%.2f V", usage.voltage))
                        }
                    }
                }

                if !usage.isBatteryPowered {
                    PopupSection("Power adapter") {
                        VStack(spacing: 3) {
                            PopupDetailRow("Power", self.adapterPower(usage))
                            if usage.adapterVoltage > 0 {
                                PopupDetailRow("Voltage", String(format: "%.2f V", usage.adapterVoltage))
                                PopupDetailRow("Current", "\(Int(usage.adapterPower / usage.adapterVoltage * 1000)) mA")
                            }
                            if usage.isCharging {
                                PopupDetailRow("Charging", "\(usage.chargingCurrent) mA at \(String(format: "%.2f V", Double(usage.chargingVoltage) / 1000))")
                            }
                        }
                    }
                }

                if let ups = usage.ups {
                    PopupSection("UPS") {
                        VStack(spacing: 3) {
                            if !ups.name.isEmpty {
                                PopupDetailRow("Name", ups.name)
                            }
                            PopupDetailRow("Charge", PopupFormat.percent(ups.level))
                            PopupDetailRow("Source", ups.powerSource)
                            PopupDetailRow("Status", ups.isCharging ? "Charging" : ups.isCharged ? "Charged" : ups.isBatteryPowered ? "On battery" : "Not charging")
                        }
                    }
                }
            }

            if self.model.processSlots > 0 {
                PopupSection("Processes") {
                    PopupProcessList(self.model.processes, slots: self.model.processSlots, value: { BatteryPopupView.watts($0.usage) })
                }
            }
        }
    }

    private func time(_ usage: Battery_Usage) -> String {
        if usage.isCharged { return "—" }
        let minutes = usage.isBatteryPowered ? usage.timeToEmpty : usage.timeToCharge
        if minutes == -1 { return "Calculating" }
        if minutes <= 0 { return "—" }
        return Double(minutes * 60).printSecondsToHoursMinutesSeconds(short: self.model.shortTime)
    }

    private func adapterPower(_ usage: Battery_Usage) -> String {
        let drawn = usage.adapterPower > 0 ? BatteryPopupView.watts(usage.adapterPower) : nil
        let rated = usage.ACwatts > 0 ? "\(usage.ACwatts) W adapter" : nil
        return [drawn, rated].compactMap { $0 }.joined(separator: " · ").ifEmpty("0 W")
    }

    static func watts(_ value: Double) -> String {
        String(format: value < 10 ? "%.2f W" : "%.1f W", value)
    }
}

// What the battery is doing, in a word or two.
struct BatteryStatusText {
    let text: String
    let color: Color
    let symbol: String?

    init(_ usage: Battery_Usage) {
        if usage.isBatteryPowered {
            self.text = "On battery"
            self.color = usage.level > 0.15 ? .secondary : .red
            self.symbol = nil
        } else if usage.isCharging {
            self.text = "Charging"
            self.color = .green
            self.symbol = "bolt.fill"
        } else if usage.isCharged || usage.level >= 1 {
            self.text = "Charged"
            self.color = .green
            self.symbol = "powerplug.fill"
        } else if usage.optimizedChargingEngaged {
            self.text = "On hold"
            self.color = .secondary
            self.symbol = "powerplug.fill"
        } else {
            self.text = "Plugged in"
            self.color = .secondary
            self.symbol = "powerplug.fill"
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        self.isEmpty ? fallback : self
    }
}
