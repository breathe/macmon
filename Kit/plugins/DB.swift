import Foundation
import SQLite3

// Small persistent key/value store for each reader's last value (so widgets show data right away
// on launch) and for values that must survive restarts, such as the Network module's totals.
// Values are JSON-encoded into one SQLite table using the system libsqlite3.
//
// `insert` only records the latest value in memory; `flush()` (called on quit) writes everything that
// changed. Callers that can't afford to lose a value in a crash pass `force: true` to write it now.
// This keeps disk writes to a handful per session instead of a stream of per-tick updates.
// All mutable state is confined to `queue`.
nonisolated public final class DB: @unchecked Sendable {
    public static let shared = DB()

private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self) // SQLITE_TRANSIENT

    // Guards every property below and serializes all SQLite access.
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.db", qos: .utility)
    private var handle: OpaquePointer?
    private var upsert: OpaquePointer?
    private var values: [String: any Codable & Sendable] = [:]
private var pending: Set<String> = []

    private init() {
        let fileManager = FileManager.default
        // UI tests use a throwaway database next to their own preferences.
        let support = Store.uiTesting
            ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("net.breatheoften.macstats.uitesting-\(UUID().uuidString)")
            : fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "net.breatheoften.macstats")
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("net.breatheoften.macstats")

        for directory in [support, temporary].compactMap({ $0 }) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if self.open(directory.appendingPathComponent("macstats.sqlite").path) { return }
        }
        error_msg("DB: cannot open a database; values will not persist")
    }

    deinit {
        sqlite3_finalize(self.upsert)
        sqlite3_close(self.handle)
    }

    private func open(_ path: String) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return false
        }
        // WAL + NORMAL sync: crash-safe for the database, at most the last write lost on power failure,
        // and far fewer fsyncs than the default rollback journal.
        let schema = """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS kv (
                key TEXT PRIMARY KEY NOT NULL,
                value BLOB NOT NULL,
                updated_at REAL NOT NULL
            ) WITHOUT ROWID;
            """
        var statement: OpaquePointer?
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "INSERT INTO kv (key, value, updated_at) VALUES (?1, ?2, ?3) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at", -1, &statement, nil) == SQLITE_OK else {
            error_msg("DB: cannot initialize \(path): \(String(cString: sqlite3_errmsg(db)))")
            sqlite3_finalize(statement)
            sqlite3_close(db)
            return false
        }
        self.handle = db
        self.upsert = statement
        return true
    }

    // Loads the stored value for `key`, if any, so `findOne` can return it.
    public func setup<T: Codable & Sendable>(_ type: T.Type, _ key: String) {
        self.queue.sync {
            guard let data = self.read(key), let value = try? JSONDecoder().decode(type, from: data) else { return }
            self.values[key] = value
        }
    }

    public func findOne<T: Decodable>(_ type: T.Type, key: String) -> T? {
        self.queue.sync { self.values[key] as? T }
    }

    // Records the latest value in memory; with `force`, also writes it to disk immediately.
    public func insert(key: String, value: any Codable & Sendable, force: Bool = false) {
        self.queue.async {
            self.values[key] = value
            if force {
                self.write(key)
            } else {
                self.pending.insert(key)
            }
        }
    }

    // Writes every value recorded since it was last written. Call before the app quits.
    public func flush() {
        self.queue.sync {
            for key in self.pending { self.write(key) }
        }
    }

    // MARK: - on `queue` only

    private func read(_ key: String) -> Data? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(self.handle, "SELECT value FROM kv WHERE key = ?1", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, DB.transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    private func write(_ key: String) {
        self.pending.remove(key)
        guard let statement = self.upsert, let value = self.values[key],
              let data = try? JSONEncoder().encode(value) else { return }
        let now = Date()
        sqlite3_reset(statement)
        sqlite3_bind_text(statement, 1, key, -1, DB.transient)
        _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), DB.transient) }
        sqlite3_bind_double(statement, 3, now.timeIntervalSince1970)
        if sqlite3_step(statement) != SQLITE_DONE {
            error_msg("DB: write \(key) failed: \(String(cString: sqlite3_errmsg(self.handle)))")
            self.pending.insert(key)
        }
    }
}
