import AppKit
import Darwin
import ServiceManagement
import Kit

// `macmon health [--json] [--within SECONDS] [--deep | --deep-now]`: whether the installed macmon is as provable's service
// model (provable's proofs/service.lean) says it should be. provable asks it before and after a check
// borrows the service, and after a deployment. Exit 0 when healthy; 1 with one line per condition
// that didn't hold, after retrying for `--within` seconds (default 15).
//
// 1. Exactly one macmon runs, from /Applications/macmon.app, and launchd is its parent (its agent
//    started it, not Finder or `open`).
// 2. The helper is registered and enabled, and launchd runs it from inside /Applications/macmon.app
//    (a registration that moved to another copy starts it from there, or not at all).
// 3. The helper answers within 2 s, at the version the installed app carries.
// 4. With `--deep`: the helper does what this build's tests ask of it, checked on the helper itself
//    (the deployed app carries no tests). A one-second watch of this process, with looks: the first
//    line at the installed version, covering `look` and saying it dedupes them; this process's open
//    of a file it made; one look for that file however often it is asked about; a miss with its
//    path; and the last line. It starts a kernel trace, so it runs once per helper version: the
//    version and time it last passed are kept (preferences, `health_deepPassed`), and later runs
//    say so without tracing until the installed helper is another version. `--deep-now` runs it
//    regardless. When kernel tracing is in use (a run being observed), it isn't run now: no
//    failure, and nothing kept.
//
// It reads the kernel's process table and asks the helper; it spawns nothing (invariant 4).
enum HealthCommand {
    static let bundleID = "net.breatheoften.macstats"
    static let helperName = "net.breatheoften.macstats.SMC.Helper"

    static func run(_ arguments: [String]) -> Int32 {
        let json = arguments.contains("--json")
        var within = 15.0
        if let i = arguments.firstIndex(of: "--within"), i + 1 < arguments.count, let value = Double(arguments[i + 1]) {
            within = value
        }
        let started = Date()
        var (problems, testCopies) = self.check()
        while !problems.isEmpty && Date().timeIntervalSince(started) + 1 < within {
            Thread.sleep(forTimeInterval: 1)
            (problems, testCopies) = self.check()
        }
        var deep: Deep?
        if problems.isEmpty, arguments.contains("--deep") || arguments.contains("--deep-now") {
            deep = self.deep(force: arguments.contains("--deep-now"))
            if let failed = deep?.failed { problems.append("the helper's deep check failed: \(failed)") }
        }
        let seconds = Date().timeIntervalSince(started)
        if json {
            var report: [String: Any] = ["schema": "macmon.health.v1", "healthy": problems.isEmpty,
                                         "problems": problems, "test_copies": testCopies,
                                         "seconds": (seconds * 1000).rounded() / 1000]
            if let deep { report["deep"] = deep.json }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                print(String(decoding: data, as: UTF8.self))
            }
        } else {
            if problems.isEmpty { print("healthy") } else { problems.forEach { print($0) } }
            if let line = deep?.line { print(line) }
            testCopies.forEach { print("test copy (not counted): \($0)") }
        }
        return problems.isEmpty ? 0 : 1
    }

    private static func describe(_ app: NSRunningApplication) -> String {
        let pid = app.processIdentifier
        let args = SingleInstance.arguments(pid)?.dropFirst().joined(separator: " ") ?? "?"
        var info = proc_bsdinfo()
        let started = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0
            ? Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)).formatted(date: .omitted, time: .standard) : "?"
        let test = SingleInstance.isTestCopy(pid) ? " (test copy)" : ""
        return "\(pid)\(test) started \(started), \(app.bundleURL?.path ?? "?"), arguments: \(args.isEmpty ? "none" : args)"
    }

    // The problems, and the test copies running (listed, not counted: one may run beside the
    // installed app during a deployment, as idle_cost's and view_cost's do).
    static func check() -> (problems: [String], testCopies: [String]) {
        var problems: [String] = []
        let place = SMCHelper.place.path

        // 1. One instance that isn't a test copy (Stats/SingleInstance.swift), at the place, started
        // by launchd.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: self.bundleID)
            .filter { $0.processIdentifier != getpid() }
        let tests = running.filter { SingleInstance.isTestCopy($0.processIdentifier) }
        let apps = running.filter { app in !tests.contains { $0.processIdentifier == app.processIdentifier } }
        if apps.isEmpty {
            problems.append("macmon isn't running")
        } else if apps.count > 1 {
            // Each by pid, start, place and arguments, so what started an extra one can be looked
            // up (Stats/SingleInstance.swift).
            problems.append("\(apps.count) macmons are running: \(apps.map { self.describe($0) }.joined(separator: "; "))")
        }
        for app in apps {
            let path = app.bundleURL?.resolvingSymlinksInPath().path ?? "?"
            if path != place { problems.append("macmon \(app.processIdentifier) runs from \(path), not \(place)") }
            if let parent = self.parent(of: app.processIdentifier), parent != 1 {
                problems.append("macmon \(app.processIdentifier) was started by process \(parent), not by launchd (its agent)")
            }
        }

        // 2. Registered, and launchd runs the helper from inside the place.
        // Asking macOS for the status moves the registration to whichever copy asks, so only the
        // installed copy asks; any other copy relies on where launchd runs the helper from (below).
        if SMCHelper.atPlace {
            let status = SMAppService.daemon(plistName: "\(self.helperName).plist").status
            if status != .enabled { problems.append("the helper's registration is \(self.describe(status)), not enabled") }
        }

        // 3. It answers in time, at the installed version.
        if let running = PrivilegedHelper.shared.version(within: 2) {
            if let installed = self.installedHelperVersion(place: place), running != installed {
                problems.append("the helper runs version \(running); the installed app has \(installed)")
            }
            for path in self.processPaths(named: self.helperName) where !path.hasPrefix(place + "/") {
                problems.append("launchd runs the helper from \(path), outside \(place)")
            }
        } else {
            problems.append("the helper doesn't answer within 2 s")
        }
        return (problems, tests.map { self.describe($0) })
    }

    // MARK: - The deep check

    struct Deep {
        var version: String
        var passedAt: String?   // when it last passed for this version
        var ran: Bool           // traced now, rather than said from the last pass
        var failed: String?
        var notNow: String?     // not run now, and why

        var line: String? {
            if let notNow { return "deep check not run now: \(notNow)" }
            if self.failed != nil { return nil }
            return "helper \(self.version) passed the deep check at \(self.passedAt ?? "?")" + (self.ran ? " (just now)" : "")
        }
        var json: [String: Any] {
            var out: [String: Any] = ["version": self.version, "ran": self.ran]
            if let passedAt { out["passed_at"] = passedAt }
            if let failed { out["failed"] = failed }
            if let notNow { out["not_now"] = notNow }
            return out
        }
    }

    static let deepKey = "health_deepPassed"

    private static func deep(force: Bool) -> Deep {
        let version = self.installedHelperVersion(place: SMCHelper.place.path) ?? "?"
        // "<version> <time>", from the last pass.
        let kept = Store.shared.string(key: self.deepKey, defaultValue: "").split(separator: " ", maxSplits: 1).map(String.init)
        if !force, kept.count == 2, kept[0] == version {
            return Deep(version: version, passedAt: kept[1], ran: false)
        }
        switch self.watchProbe(version: version) {
        case .passed:
            let at = Date().formatted(.iso8601)
            Store.shared.set(key: self.deepKey, value: "\(version) \(at)")
            return Deep(version: version, passedAt: at, ran: true)
        case .busy(let why):
            return Deep(version: version, passedAt: kept.count == 2 && kept[0] == version ? kept[1] : nil, ran: false, notNow: why)
        case .failed(let why):
            return Deep(version: version, ran: true, failed: why)
        }
    }

    private enum Probe { case passed, busy(String), failed(String) }

    // A one-second watch of this process with looks, against what this build's helper writes.
    private static func watchProbe(version: String) -> Probe {
        let fm = FileManager.default
        let base = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) } ?? NSTemporaryDirectory()
        let folder = URL(fileURLWithPath: base).appendingPathComponent("macmon health deep \(UUID().uuidString)")
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return .failed("can't make \(folder.path)") }
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("probe").path
        let missing = folder.appendingPathComponent("missing").path
        let out = folder.appendingPathComponent("observed.jsonl")
        guard fm.createFile(atPath: file, contents: Data("x".utf8)), fm.createFile(atPath: out.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: out) else { return .failed("can't write in \(folder.path)") }
        defer { try? handle.close() }

        switch PrivilegedHelper.shared.watch(root: getpid(), looks: true, output: handle) {
        case .none: return .failed("the helper didn't answer the watch")
        case .some(.some(let why)) where why.hasPrefix("busy"): return .busy(why)
        case .some(.some(let why)): return .failed("the helper can't watch: \(why)")
        case .some(.none): break
        }
        var info = stat()
        let fd = open(file, O_RDONLY)
        if fd >= 0 { close(fd) }
        for _ in 0..<3 { _ = stat(file, &info) }
        _ = access(missing, F_OK)
        Thread.sleep(forTimeInterval: 0.3)
        guard PrivilegedHelper.shared.stopWatching() == true else { return .failed("the watch didn't stop") }

        let lines = ((try? String(contentsOf: out, encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        func mine(_ kind: String, _ path: String) -> [[String: Any]] {
            lines.filter { $0["kind"] as? String == kind && $0["path"] as? String == path && ($0["pid"] as? NSNumber)?.int32Value == getpid() }
        }
        guard let first = lines.first, first["kind"] as? String == "observer", first["ready"] as? Bool == true else { return .failed("no ready first line") }
        if first["version"] as? String != version { return .failed("the watch says version \(first["version"] ?? "?"), the installed helper is \(version)") }
        if !((first["covers"] as? [String]) ?? []).contains("look") || first["dedupes"] as? [String] != ["look"] {
            return .failed("the first line doesn't cover looks: \(first)")
        }
        if mine("open", file).count != 1 { return .failed("\(mine("open", file).count) open lines for \(file), not 1") }
        if mine("look", file).count != 1 { return .failed("\(mine("look", file).count) look lines for \(file) asked about three times, not 1") }
        if mine("look", missing).first?["ok"] as? Bool != false { return .failed("no failed look for \(missing)") }
        if lines.last?["kind"] as? String != "observed" { return .failed("no last line") }
        return .passed
    }

    private static func installedHelperVersion(place: String) -> String? {
        let url = URL(fileURLWithPath: place).appendingPathComponent("Contents/Library/LaunchServices/\(self.helperName)")
        return (CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    private static func describe(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "not registered"
        case .enabled: return "enabled"
        case .requiresApproval: return "waiting for approval in Login Items"
        case .notFound: return "not found"
        @unknown default: return "unknown (\(status.rawValue))"
        }
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    // Executable paths of the running processes whose file is named `name`.
    private static func processPaths(named name: String) -> [String] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(count).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            let path = String(cString: buffer)
            return (path as NSString).lastPathComponent == name ? path : nil
        }
    }
}
