import Cocoa
import Kit

// What provable says of the repositories it runs in, as it publishes it (`provable.status.v2`,
// provable's docs/reference.md, `provable status`). provable owns the meaning; this only decodes
// what it wrote and shows it. Every field but the level is optional, so a newer provable that adds
// or drops one still reads.
nonisolated public struct ProvableStatus: Codable, Sendable, Equatable {
    public var schema: String?
    public var at: String?
    public var level: String
    public var reasons: [String]?
    public var machine: Machine?
    public var repositories: [Repository]?

    nonisolated public struct Machine: Codable, Sendable, Equatable {
        public var held: [String]?
        public var waiting: [String]?
    }

    nonisolated public struct Repository: Codable, Sendable, Equatable {
        public var folder: String
        public var level: String?
        public var updated_at: String?
        public var unread: String?
        public var checks: [Check]?
        public var takes: [Take]?
        public var running: [Running]?
        public var targets: [Target]?

        public var name: String { (self.folder as NSString).lastPathComponent }
    }

    nonisolated public struct Check: Codable, Sendable, Equatable {
        public var check: String
        public var level: String?
        public var state: String?
        public var cause: Cause?
        public var run: String?
        public var command: String?
        public var ended: String?
        public var record: String?
        public var every: Double?
        public var last_passed: String?
        public var due_in_seconds: Double?
        public var why: String?
        public var failing_since: String?
        public var summary: String?
    }

    nonisolated public struct Cause: Codable, Sendable, Equatable {
        public var code: String?
        public var summary: String?
    }

    nonisolated public struct Take: Codable, Sendable, Equatable {
        public var input: String
        public var level: String?
        public var commit: String?
        public var ended: String?
        public var at: String?
        public var said: String?
        public var brings: String?
    }

    // A target's newest admitted commit and where this machine stands with it (v2): the followers
    // that took it (`followed_by`), the deployments that put it in place (`deployed_by`, what
    // "runs it" means), those that want it and haven't installed it (`waiting`), and deployments
    // or followers still on an earlier admitted commit (`behind`).
    nonisolated public struct Target: Codable, Sendable, Equatable {
        public var target: String
        public var level: String?
        public var commit: String?
        public var at: String?
        public var followed_by: [String]?
        public var deployed_by: [String]?
        public var waiting: [Waiting]?
        public var behind: [String]?
        public var why: String?
    }

    // A deployment that wants the admitted commit: `outcome` not_yet (said, not judged), held or
    // failed, or none before its first attempt; `why` is its command's last line or hold summary.
    nonisolated public struct Waiting: Codable, Sendable, Equatable {
        public var deployment: String
        public var outcome: String?
        public var attempts: Int?
        public var since: String?
        public var why: String?
    }

    nonisolated public struct Running: Codable, Sendable, Equatable {
        public var run: String?
        public var command: String?
        public var started: String?
        public var checks: [String]?
    }

    public init(level: String, reasons: [String]? = nil) {
        self.level = level
        self.reasons = reasons
    }

    // What the reader publishes when there is no document to read.
    static func unread(_ why: String) -> ProvableStatus {
        ProvableStatus(level: ProvableStatus.unknown, reasons: [why])
    }
    static let unknown = "unknown"

    public var failingChecks: Int {
        (self.repositories ?? []).reduce(0) { $0 + ($1.checks ?? []).filter { $0.level == "failing" }.count }
    }

    // A timestamp provable wrote (RFC 3339, milliseconds).
    public static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

// The provable module: one glyph for the level provable gives everything it runs, and a popup with
// what in each repository is not ok. It reads only the document provable publishes, when provable
// rewrites it (StatusReader): no timer, no tool started.
public class Provable: Module {
    private let popupView: Popup = Popup(.provable)
    private var reader: StatusReader?

    public init() {
        super.init(moduleType: .provable, popup: self.popupView)
        guard self.available else { return }

        self.reader = StatusReader(folder: StatusReader.defaultFolder) { [weak self] value in
            self?.callback(value)
        }
        self.setReaders([self.reader])
    }

    // Shown only on a Mac where provable has run (its cache folder is there).
    public override func isAvailable() -> Bool {
        FileManager.default.fileExists(atPath: StatusReader.defaultFolder.path)
    }

    private func callback(_ value: ProvableStatus?) {
        guard let value else { return }
        self.popupView.callback(value)

        let color = Provable.color(value.level)
        let text = Provable.text(value)
        self.menuBar.widgets.filter { $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as DotWidget: widget.setValue(color)
            case let widget as TextWidget: widget.setValue(text)
            default: break
            }
        }
    }

    static func color(_ level: String?) -> NSColor {
        switch level {
        case "ok": return .systemGreen
        case "attention": return .systemOrange
        case "failing": return .systemRed
        default: return .systemGray
        }
    }

    static func text(_ status: ProvableStatus) -> String {
        switch status.level {
        case "ok": return "ok"
        case "failing": return "\(max(status.failingChecks, 1)) failing"
        case ProvableStatus.unknown: return "?"
        default: return status.level
        }
    }
}
