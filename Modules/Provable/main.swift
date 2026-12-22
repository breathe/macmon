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
    public var reasons: [Reason]?
    // What passed and wrote where nothing was predicted, one line each: never part of the level.
    public var notices: [Notice]?
    public var machine: Machine?
    public var repositories: [Repository]?

    nonisolated public struct Machine: Codable, Sendable, Equatable {
        public var held: [String]?
        public var waiting: [String]?
        // Deployments whose verify command passed and wrote to its standard error.
        public var noise: [Noise]?
        // Requests for root on other machines that wait for this one's approval.
        public var root_pending: [RootPending]?
    }

    // Why the level is what it is, a line each. v3 wrote lines; v4 writes `{kind, text}`, the kind
    // saying what of `machine` or a repository it is, so what the popup shows structured (a request
    // for root) isn't shown again as a line. Either is read, so neither version blanks the module.
    nonisolated public struct Reason: Codable, Sendable, Equatable {
        public var kind: String?
        public var text: String

        public init(_ text: String, kind: String? = nil) { self.text = text; self.kind = kind }

        private enum Keys: String, CodingKey { case kind, text }

        public init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                self.init(text)
                return
            }
            let object = try decoder.container(keyedBy: Keys.self)
            self.init(try object.decode(String.self, forKey: .text), kind: try object.decodeIfPresent(String.self, forKey: .kind))
        }
    }

    // A notice: v3 a line, v4 `{text, log}`.
    nonisolated public struct Notice: Codable, Sendable, Equatable {
        public var text: String
        public var log: String?

        public init(_ text: String, log: String? = nil) { self.text = text; self.log = log }

        private enum Keys: String, CodingKey { case text, log }

        public init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                self.init(text)
                return
            }
            let object = try decoder.container(keyedBy: Keys.self)
            self.init(try object.decode(String.self, forKey: .text), log: try object.decodeIfPresent(String.self, forKey: .log))
        }
    }

    nonisolated public struct RootPending: Codable, Sendable, Equatable {
        public var host: String
        public var id: String
        public var command: String
        public var asked_by: String?
        public var expires: String?
        // The command that approves it, from this Mac.
        public var approve: String
    }

    // What a step that passed wrote to its standard error (`notices` says it in a line).
    nonisolated public struct Noise: Codable, Sendable, Equatable {
        public var deployment: String?
        public var lines: Int?
        public var log: String?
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
        public var noise: Noise?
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
        self.reasons = reasons?.map { Reason($0) }
    }

    // What the reader publishes when there is no document to read.
    static func unread(_ why: String) -> ProvableStatus {
        ProvableStatus(level: ProvableStatus.unknown, reasons: [why])
    }
    static let unknown = "unknown"

    // Each notice with the log that holds it all: v4 says it. v3 wrote `notices` from the machine's
    // noise and then each repository's checks' noise, in that order, so the two lists pair up;
    // when they don't, the notices are shown without their logs.
    public var noticeLogs: [(text: String, log: String?)] {
        let notices = self.notices ?? []
        if notices.contains(where: { $0.log != nil }) { return notices.map { ($0.text, $0.log) } }
        let noise = (self.machine?.noise ?? []) + (self.repositories ?? []).flatMap { ($0.checks ?? []).compactMap(\.noise) }
        guard noise.count == notices.count else { return notices.map { ($0.text, nil) } }
        return zip(notices, noise).map { ($0.text, $1.log) }
    }

    // The reasons the header lists: those of a kind the popup shows in a section of its own (v4's
    // `root_pending`, shown with the command that approves it) are left out.
    public var listedReasons: [String] {
        let shown: Set<String> = (self.machine?.root_pending ?? []).isEmpty ? [] : ["root_pending"]
        return (self.reasons ?? []).filter { !shown.contains($0.kind ?? "") }.map(\.text)
    }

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
