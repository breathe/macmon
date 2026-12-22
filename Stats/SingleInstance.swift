import Cocoa
import Kit

// At most one macmon that isn't a test copy runs in a user session, whatever started it: the
// launch agent, Finder, or macOS itself. When a test copy of the installed build quits (idle_cost
// and view_cost run one), MenuBarAgent can relaunch "the app" to rehost its status items, and
// macOS starts the copy in /Applications with no arguments beside the agent's (Dec 10, 2026, three
// times: "Asked to bootstrap a new process with identity app<application.net.breatheoften...>").
// Test copies are left out on both sides: they run beside the installed app. A test copy is one
// started with `--ui-testing` (idle_cost, view_cost, UI tests) or hosting XCTest's unit tests
// (XCTest sets XCTestConfigurationFilePath in its environment).
enum SingleInstance {
    // Called at launch, before the app starts. Exits 0 when another copy should stay (the launch
    // agent then doesn't start this one again: KeepAlive SuccessfulExit=false).
    static func claim() {
        guard !Store.uiTesting, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != getpid() && !Self.isTestCopy($0.processIdentifier) }
        guard !others.isEmpty else { return }
        // The installed copy wins over one from anywhere else (an old build opened from a folder,
        // say), and the launch agent's over any started outside it: macOS can relaunch the installed
        // app just before the agent starts it, and if the agent's then left, no agent would run the
        // one that stays (Dec 22, 2026, once in about 70 restarts after a measurement). Otherwise
        // the copy already running stays and this one goes.
        let installed = { (app: NSRunningApplication) in
            app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == SMCHelper.place.path
        }
        if SMCHelper.atPlace, LaunchAtLogin.startedByAgent || others.allSatisfy({ !installed($0) }) {
            others.forEach { other in
                info("another macmon (pid \(other.processIdentifier), \(other.bundleURL?.path ?? "?")) is running; this copy takes over")
                kill(other.processIdentifier, SIGTERM) // a relaunch, not a quit: it keeps its keep-awake mode for this copy
            }
            // Gone before this one reads what they left, up to 5 s.
            for _ in 0..<100 where others.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(50_000) }
            return
        }
        info("another macmon (pid \(others.map { $0.processIdentifier })) is running; this copy (\(Bundle.main.bundlePath)) exits")
        exit(0)
    }

    // Whether that process is a test copy: its arguments and environment, from the kernel.
    static func isTestCopy(_ pid: pid_t) -> Bool {
        guard let process = Self.read(pid) else { return false }
        return process.arguments.contains("--ui-testing")
            || process.environment.contains { $0.hasPrefix("XCTestConfigurationFilePath=") }
    }

    // A process's arguments, or nil when they can't be read.
    static func arguments(_ pid: pid_t) -> [String]? {
        Self.read(pid)?.arguments
    }

    // A process's arguments and environment (KERN_PROCARGS2: argc, the executable path, argv, then
    // the environment), or nil when they can't be read (another user's process, say).
    private static func read(_ pid: pid_t) -> (arguments: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 } // the executable path
        while index < size, buffer[index] == 0 { index += 1 } // its padding
        var strings: [String] = []
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            guard index > start else { break } // the environment ends at an empty string
            strings.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        let count = min(Int(argc), strings.count)
        return (Array(strings[..<count]), Array(strings[count...]))
    }
}
