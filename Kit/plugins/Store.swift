import Cocoa

// Typed access to the app's preferences. A thin wrapper over UserDefaults, which already caches
// values in memory and is safe to use from any thread, so Store is Sendable and can be called from
// readers on background queues as well as from the UI.
nonisolated public final class Store: Sendable {
    public static let shared = Store(defaults: Store.launchDefaults())
    
    // UI tests (`--ui-testing`) get a fresh preferences suite of their own, so they never touch the
    // user's settings. First-run setup counts as done unless the test asks for it (`--show-setup`).
    public static let uiTesting = CommandLine.arguments.contains("--ui-testing")
    
    private static func launchDefaults() -> UserDefaults {
        guard Store.uiTesting, let suite = UserDefaults(suiteName: "net.breatheoften.macstats.uitesting") else { return .standard }
        // `--keep-preferences` relaunches on the previous run's test preferences (to check they were saved).
        if !CommandLine.arguments.contains("--keep-preferences") {
            suite.removePersistentDomain(forName: "net.breatheoften.macstats.uitesting")
        }
        if !CommandLine.arguments.contains("--show-setup") {
            suite.set(true, forKey: "setupProcess")
        }
        return suite
    }

    // UserDefaults is documented as thread-safe but not marked Sendable in the SDK.
    nonisolated(unsafe) private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func exist(key: String) -> Bool {
        self.defaults.object(forKey: key) != nil
    }

    public func remove(_ key: String) {
        self.defaults.removeObject(forKey: key)
    }

    public func bool(key: String, defaultValue value: Bool) -> Bool {
        self.defaults.object(forKey: key) as? Bool ?? value
    }

    public func string(key: String, defaultValue value: String) -> String {
        self.defaults.object(forKey: key) as? String ?? value
    }

    public func int(key: String, defaultValue value: Int) -> Int {
        self.defaults.object(forKey: key) as? Int ?? value
    }

    public func array(key: String, defaultValue value: [Any]) -> [Any] {
        self.defaults.object(forKey: key) as? [Any] ?? value
    }

    public func data(key: String) -> Data? {
        self.defaults.object(forKey: key) as? Data
    }

    public func set(key: String, value: Bool) { self.defaults.set(value, forKey: key) }
    public func set(key: String, value: String) { self.defaults.set(value, forKey: key) }
    public func set(key: String, value: Int) { self.defaults.set(value, forKey: key) }
    public func set(key: String, value: Data) { self.defaults.set(value, forKey: key) }
    public func set(key: String, value: [Any]) { self.defaults.set(value, forKey: key) }

    // Removes every preference this app has stored.
    public func reset() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        self.defaults.removePersistentDomain(forName: id)
    }

    public func export(to url: URL) {
        guard let id = Bundle.main.bundleIdentifier,
              let dictionary = self.defaults.persistentDomain(forName: id) else { return }
        NSDictionary(dictionary: dictionary).write(to: url, atomically: true)
    }

    // Replaces all preferences with the contents of `url` and restarts the app to apply them.
    @MainActor
    public func `import`(from url: URL) {
        guard let id = Bundle.main.bundleIdentifier,
              let dictionary = NSDictionary(contentsOf: url) as? [String: Any] else { return }
        self.defaults.setPersistentDomain(dictionary, forName: id)
        restartApp(self)
    }
}
