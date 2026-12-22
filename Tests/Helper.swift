import XCTest
import Kit

// Talks to the real privileged helper; skipped when it isn't installed and approved.
final class HelperTests: XCTestCase {
    // The helper these tests talk to is the installed one, which launchd runs from
    // /Applications/macmon.app: a build that bumps the helper's version is tested against the
    // older helper until its deployment installs it. Tests of what that build changed are then
    // skipped, saying so (and run once it is installed); a running helper newer than this build's,
    // or different without being older, fails.
    private func skipUnlessHelperIsThisBuilds() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/net.breatheoften.macstats.SMC.Helper")
        let info = try XCTUnwrap(CFBundleCopyInfoDictionaryForURL(helperURL as CFURL) as? [String: Any])
        let bundled = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let running = try XCTUnwrap(PrivilegedHelper.shared.version(), "helper did not answer")
        print("helper: running \(running), bundled \(bundled)")
        if running.compare(bundled, options: .numeric) == .orderedAscending {
            throw XCTSkip("the installed helper is \(running), older than this build's \(bundled): it is replaced when this build is deployed")
        }
        XCTAssertEqual(running, bundled)
    }

    // The app restarts an outdated helper at launch; tests must run against the bundled version.
    func testRunningHelperMatchesBundledVersion() throws {
        try self.skipUnlessHelperIsThisBuilds()
    }
    
    func testProcessTimesCoverSystemProcesses() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let times = try XCTUnwrap(PrivilegedHelper.shared.processStats(), "no reply from helper")
        print("helper: \(times.count) processes")
        XCTAssertGreaterThan(times.count, 300)
        XCTAssertTrue(times.contains { $0.pid == 0 && $0.name == "kernel_task" }, "kernel_task missing")
        let windowServer = times.first { $0.name == "WindowServer" }
        XCTAssertNotNil(windowServer, "WindowServer missing")
        XCTAssertGreaterThan(windowServer?.cpuTime ?? 0, 0)
        XCTAssertGreaterThan(windowServer?.memory ?? 0, 0, "memory footprint missing")
        XCTAssertTrue(times.contains { $0.energy > 0 }, "no process reports energy")
        XCTAssertTrue(times.contains { $0.diskRead > 0 || $0.diskWritten > 0 }, "no process reports disk I/O")
        let top = times.sorted { $0.energy > $1.energy }.prefix(3).map { "\($0.name) \($0.energy / 1_000_000_000) J" }
        print("helper: WindowServer memory \((windowServer?.memory ?? 0) / 1_048_576) MiB; most energy: \(top)")
    }
    
    func testNetworkStatsCoverSystemProcesses() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let first = try XCTUnwrap(PrivilegedHelper.shared.networkStats(), "no reply from helper")
        Thread.sleep(forTimeInterval: 1.5)
        let second = try XCTUnwrap(PrivilegedHelper.shared.networkStats())
        let names = Set(second.map(\.name))
        print("helper network: \(second.count) processes; system daemons seen: \(["mDNSResponder", "apsd", "trustd", "nsurlsessiond", "configd", "netbiosd", "rapportd"].filter(names.contains))")
        let top = second.sorted { $0.received > $1.received }.prefix(5).map { "\($0.name) rx \($0.received / 1024) KiB tx \($0.sent / 1024) KiB" }
        print("helper network top: \(top)")
        XCTAssertGreaterThan(second.count, 5)
        // Totals never shrink between snapshots (closed connections are kept).
        let before = Dictionary(first.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        for process in second {
            guard let old = before[process.pid] else { continue }
            XCTAssertGreaterThanOrEqual(process.received, old.received, "\(process.name) received went backwards")
            XCTAssertGreaterThanOrEqual(process.sent, old.sent, "\(process.name) sent went backwards")
        }
    }
    
    // A kernel trace through the helper sees file I/O per process and file with SIP on: write and
    // read back a file of known size while tracing, and find it attributed to this process.
    func testTraceFileIOAttributesFiles() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let size = 8 << 20
        // A burst of system-wide activity can overflow the kernel buffer; the trace then says
        // `lost`, and our file may be among what was dropped. Try again rather than fail on load
        // we don't control.
        for attempt in 1...3 {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("macmon unit test (file traced by the helper) \(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: url) }
            let work = Thread {
                Thread.sleep(forTimeInterval: 0.5)
                let chunk = Data(repeating: 0x5A, count: 1 << 20)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                guard let handle = try? FileHandle(forUpdating: url) else { return }
                for _ in 0..<(size >> 20) { handle.write(chunk) }
                try? handle.synchronize()
                try? handle.seek(toOffset: 0)
                _ = try? handle.readToEnd()
                try? handle.close()
            }
            work.start()
            let trace = try XCTUnwrap(PrivilegedHelper.shared.traceFileIO(seconds: 3), "no reply from helper")
            // The kernel has one trace buffer; a run observed by `macmon trace` holds it.
            try XCTSkipIf(trace.status.hasPrefix("busy"), trace.status)
            print(String(format: "trace %d: %@, %.1f s, %d events, lost %@, took over background %@, helper CPU %.2f s, %d entries",
                         attempt, trace.status, trace.duration, trace.events, String(trace.lost), String(trace.tookOverBackgroundTrace), trace.helperCPU, trace.files.count))
            for f in trace.files.prefix(10) {
                print(String(format: "trace: %-22@ %6d  r %8.1f KB w %8.1f KB (%5d calls, %6.1f ms)  disk r %8.1f KB w %8.1f KB (%4d ops, %6.1f ms)  %@",
                             f.process as NSString, f.pid, Double(f.read) / 1e3, Double(f.written) / 1e3, Int(f.calls), Double(f.callTime) / 1e6,
                             Double(f.diskRead) / 1e3, Double(f.diskWritten) / 1e3, Int(f.diskOps), Double(f.diskTime) / 1e6, f.path as NSString))
            }
            XCTAssertEqual(trace.status, "ok")
            let mine = trace.files.filter { $0.pid == getpid() && $0.path.hasSuffix(url.lastPathComponent) }
            if mine.isEmpty && trace.lost && attempt < 3 { continue }
            XCTAssertFalse(mine.isEmpty, "the test file is missing from the trace")
            XCTAssertGreaterThanOrEqual(mine.reduce(0) { $0 + $1.written }, UInt64(size))
            XCTAssertGreaterThanOrEqual(mine.reduce(0) { $0 + $1.read }, UInt64(size))
            break
        }
        // A second trace right after works: the first one released the kernel buffer.
        let again = try XCTUnwrap(PrivilegedHelper.shared.traceFileIO(seconds: 0.2))
        XCTAssertEqual(again.status, "ok")
    }

    // A watch (provable's observer, `macmon trace`) follows this process and what it starts: ready
    // first; this process's own open of a long path, whole; a child's fork, exec and exit; a
    // grandchild's read through a symbolic link (/etc) and a failed open; last `observed`, ended by
    // the lease. Kernel tracing is free again after.
    func testWatchFollowsAProcessTree() throws {
        try self.skipUnlessHelperIsThisBuilds()
        func real(_ path: String) -> String { realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } ?? path }
        let folder = URL(fileURLWithPath: real(FileManager.default.temporaryDirectory.path)).appendingPathComponent("macmon unit test (watch follows a process tree) \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("observed.jsonl")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        let started = try XCTUnwrap(PrivilegedHelper.shared.watch(root: getpid(), output: handle), "no reply from helper")
        // The kernel has one trace buffer; a run observed by `macmon trace` holds it.
        try XCTSkipIf(started?.hasPrefix("busy") == true, started ?? "")
        XCTAssertNil(started, "the helper can't watch: \(started ?? "")")
        let long = folder.appendingPathComponent("probe_" + String(repeating: "p", count: 234)).path
        let fd = open(long, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        defer { close(fd) }
        let missing = folder.appendingPathComponent("missing").path
        // Through a symbolic link the kernel reports only what follows the link ("real/file"): the
        // open is unresolved, as the kernel gave it, unless the file is still open to be asked.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("deep/real"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("deep/real/file").path, contents: Data("x".utf8))
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("deep/link").path, withDestinationPath: "real")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The shell lives long enough for the helper to read the folder posix_spawn gave it (a
        // process gone before then leaves its relative paths unresolved), then a cd the trace sees.
        child.arguments = ["-c", "/bin/sleep 0.1; /bin/cat /etc/hosts > /dev/null; /bin/cat missing 2> /dev/null; cd /usr/bin && /bin/cat nonexist 2> /dev/null; /bin/cat '\(folder.path)/deep/link/file' > /dev/null; /bin/cat '\(folder.path)/deep/link/gone' 2> /dev/null; true"]
        child.currentDirectoryURL = folder
        try child.run()
        child.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(PrivilegedHelper.shared.stopWatching(), true, "the watch didn't stop")

        let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let kinds = Dictionary(grouping: lines) { $0["kind"] as? String ?? "?" }.mapValues(\.count)
        print("watch: \(lines.count) lines \(kinds); last: \(lines.last ?? [:])")
        func pid(_ line: [String: Any], _ key: String = "pid") -> Int32 { (line[key] as? NSNumber)?.int32Value ?? -1 }

        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(first["kind"] as? String, "observer")
        XCTAssertEqual(first["ready"] as? Bool, true)
        XCTAssertEqual(Set(first["covers"] as? [String] ?? []), ["fork", "exec", "exit", "open", "lost"])
        let last = try XCTUnwrap(lines.last)
        XCTAssertEqual(last["kind"] as? String, "observed")
        XCTAssertEqual(last["ended"] as? String, "lease")

        let opens = lines.filter { $0["kind"] as? String == "open" }
        let probe = opens.first { pid($0) == getpid() && ($0["path"] as? String)?.contains("/probe_p") == true }
        XCTAssertEqual(probe?["path"] as? String, long, "this process's own open, its long path whole")
        XCTAssertEqual(probe?["mode"] as? String, "w")
        XCTAssertNil(probe?["resolved"])

        let shell = child.processIdentifier
        XCTAssertTrue(lines.contains { $0["kind"] as? String == "fork" && pid($0) == shell && pid($0, "ppid") == getpid() }, "the child's fork")
        XCTAssertTrue(lines.contains { $0["kind"] as? String == "exec" && pid($0) == shell }, "the child's exec")
        XCTAssertTrue(lines.contains { $0["kind"] as? String == "exit" && pid($0) == shell }, "the child's exit")
        let grandchildren = Set(lines.filter { $0["kind"] as? String == "fork" && pid($0, "ppid") == shell }.map { pid($0) })
        XCTAssertEqual(grandchildren.count, 6, "sleep and five cats")
        XCTAssertTrue(opens.contains { grandchildren.contains(pid($0)) && $0["path"] as? String == "/private/etc/hosts" && $0["mode"] as? String == "r" },
                      "a read through /etc: \(opens.filter { grandchildren.contains(pid($0)) })")
        XCTAssertTrue(opens.contains { grandchildren.contains(pid($0)) && $0["path"] as? String == missing && $0["ok"] as? Bool == false },
                      "a failed open, relative to the folder posix_spawn set: \(opens.filter { ($0["path"] as? String ?? "").contains("missing") })")
        XCTAssertTrue(opens.contains { grandchildren.contains(pid($0)) && $0["path"] as? String == "/usr/bin/nonexist" && $0["ok"] as? Bool == false },
                      "a failed open after cd: \(opens.filter { ($0["path"] as? String ?? "").contains("nonexist") })")
        let throughLink = opens.filter { ($0["path"] as? String ?? "").hasSuffix("real/file") || ($0["path"] as? String ?? "").hasSuffix("real/gone") }
        XCTAssertEqual(throughLink.count, 2, "two opens through the link: \(throughLink); the grandchildren's lines: \(lines.filter { grandchildren.contains(pid($0)) || ($0["path"] as? String ?? "").contains("deep") })")
        for open in throughLink {
            let path = open["path"] as? String ?? ""
            let whole = folder.appendingPathComponent("deep/" + (path.hasSuffix("file") ? "real/file" : "real/gone")).path
            XCTAssertTrue(path == whole || (open["resolved"] as? Bool == false && !path.hasPrefix("/")), "whole, or unresolved as the kernel gave it: \(open)")
        }
        let followed = Set(lines.filter { $0["kind"] as? String == "fork" }.map { pid($0) }).union([getpid()])
        XCTAssertFalse(opens.contains { !followed.contains(pid($0)) }, "only the opens of what is followed")

        // The kernel's trace buffer was given back.
        XCTAssertEqual(PrivilegedHelper.shared.traceFileIO(seconds: 0.2)?.status, "ok")
    }

    // A process that doesn't descend from the watch's root is followed when its program is in a
    // folder named to the watch (as an app the system starts for a run is: launchd's child). Here
    // the root is a sleeping child, and the program is this test's own host (`macmon health`, which
    // prints and exits), started by this process beside it. Nothing is copied or opened through
    // the system: a copy of an app can put a "damaged" dialog on the screen, and a copy of one of
    // the system's own programs is killed at launch.
    func testWatchAdoptsProgramsUnderNamedFolders() throws {
        try self.skipUnlessHelperIsThisBuilds()
        func real(_ path: String) -> String { realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } ?? path }
        let folder = URL(fileURLWithPath: real(FileManager.default.temporaryDirectory.path)).appendingPathComponent("macmon unit test (watch adopts programs) \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = try XCTUnwrap(Bundle.main.executableURL).resolvingSymlinksInPath()
        let programs = real(Bundle.main.bundleURL.path)
        let out = folder.appendingPathComponent("observed.jsonl")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        let root = Process()
        root.executableURL = URL(fileURLWithPath: "/bin/sleep")
        root.arguments = ["30"]
        try root.run()
        defer { root.terminate() }
        let started = try XCTUnwrap(PrivilegedHelper.shared.watch(root: root.processIdentifier, under: [programs], output: handle),
                                    "no reply from helper")
        try XCTSkipIf(started?.hasPrefix("busy") == true, started ?? "")
        XCTAssertNil(started, "the helper can't watch: \(started ?? "")")

        func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.processIdentifier
        }
        // It lives about a second (the recorder, recording this test for 1 s). A program is
        // recognised when the helper reads its start, some 10 ms later, more on a busy machine; one
        // already gone by then is missed.
        let inside = try run(program.path, ["record", "--pid", "\(getpid())", "--seconds", "1", "--out", "/dev/null"])
        let outside = try run("/bin/cat", ["/etc/services"])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(PrivilegedHelper.shared.stopWatching(), true, "the watch didn't stop")

        let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        func pid(_ line: [String: Any], _ key: String = "pid") -> Int32 { (line[key] as? NSNumber)?.int32Value ?? -1 }
        XCTAssertEqual(Set(lines.first?["follows"] as? [String] ?? []), ["descendants", "programs_under", "services_of_those"])
        let adopted = lines.filter { $0["kind"] as? String == "fork" && $0["adopted"] != nil }
        print("watch adopts: \(adopted)")
        XCTAssertEqual(adopted.map { pid($0) }, [inside], "the program in the folder (\(programs); \(program.path)), and not the same program elsewhere (\(outside)); first: \(lines.first ?? [:]); execs: \(lines.filter { $0["kind"] as? String == "exec" })")
        XCTAssertEqual(adopted.first.map { pid($0, "ppid") }, getpid(), "its real parent, which is not the root")
        XCTAssertTrue(lines.contains { $0["kind"] as? String == "open" && pid($0) == inside && ($0["path"] as? String)?.hasPrefix(programs + "/") == true },
                      "what it read of its own bundle: \(lines.filter { pid($0) == inside }.count) lines")
        XCTAssertFalse(lines.contains { pid($0) == outside }, "nothing of the one outside the folder")
    }

    // With looks, a watch also says what was asked about and not opened (stat, lstat, access,
    // fstatat, readlink): each once per process for the same path and outcome, with failed ones
    // (a search-path miss is a dependency) and paths relative to a folder's descriptor made whole.
    func testWatchWritesLooksOncePerProcess() throws {
        try self.skipUnlessHelperIsThisBuilds()
        func real(_ path: String) -> String { realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } ?? path }
        let folder = URL(fileURLWithPath: real(FileManager.default.temporaryDirectory.path)).appendingPathComponent("macmon unit test (watch writes looks) \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("source.c").path
        FileManager.default.createFile(atPath: file, contents: Data("x".utf8))
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "source.c")
        let out = folder.appendingPathComponent("observed.jsonl")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }

        let started = try XCTUnwrap(PrivilegedHelper.shared.watch(root: getpid(), looks: true, output: handle), "no reply from helper")
        try XCTSkipIf(started?.hasPrefix("busy") == true, started ?? "")
        XCTAssertNil(started, "the helper can't watch: \(started ?? "")")
        var info = stat()
        for _ in 0..<3 { XCTAssertEqual(stat(file, &info), 0) }        // the same look three times: one line
        XCTAssertEqual(lstat(folder.appendingPathComponent("link").path, &info), 0)
        XCTAssertNotEqual(access(folder.appendingPathComponent("missing.h").path, F_OK), 0) // a miss
        let dir = open(folder.path, O_RDONLY | O_DIRECTORY)
        defer { close(dir) }
        XCTAssertEqual(fstatat(dir, "source.c", &info, 0), 0)           // relative to a folder's descriptor
        var buffer = [CChar](repeating: 0, count: 64)
        XCTAssertGreaterThan(readlink(folder.appendingPathComponent("link").path, &buffer, buffer.count), 0)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(PrivilegedHelper.shared.stopWatching(), true, "the watch didn't stop")

        let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let first = try XCTUnwrap(lines.first)
        XCTAssertEqual(Set(first["covers"] as? [String] ?? []), ["fork", "exec", "exit", "open", "lost", "look"])
        XCTAssertEqual(first["dedupes"] as? [String], ["look"])
        let looks = lines.filter { $0["kind"] as? String == "look" && ($0["pid"] as? NSNumber)?.int32Value == getpid() }
        let mine = looks.filter { ($0["path"] as? String)?.hasPrefix(folder.path + "/") == true }
        print("looks: \(looks.count) of this process, \(mine.count) in the test's folder: \(mine)")
        let ofFile = mine.filter { $0["path"] as? String == file }
        XCTAssertEqual(ofFile.count, 1, "stat three times and fstatat once: one look, written once (\(ofFile))")
        XCTAssertNil(ofFile.first?["ok"])
        XCTAssertNil(ofFile.first?["resolved"])
        XCTAssertTrue(mine.contains { $0["path"] as? String == folder.appendingPathComponent("link").path }, "lstat and readlink of the link, not followed")
        XCTAssertTrue(mine.contains { $0["path"] as? String == folder.appendingPathComponent("missing.h").path && $0["ok"] as? Bool == false },
                      "the miss, with its path")
        XCTAssertFalse(lines.contains { $0["kind"] as? String == "open" && $0["path"] as? String == file }, "asked about, never opened")
    }

    // The kernel ledger gives graphics memory for any process without root, WindowServer included.
    func testLedgerGraphicsMemoryWithoutRoot() throws {
        let own = try XCTUnwrap(ProcessLedger.graphics(pid: getpid()), "ledger() unreadable for our own process")
        XCTAssertLessThan(own.total, 64 << 30)
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved (needed only to find WindowServer's pid)")
        let ws = try XCTUnwrap(PrivilegedHelper.shared.processStats()?.first { $0.name == "WindowServer" }?.pid)
        let graphics = try XCTUnwrap(ProcessLedger.graphics(pid: ws), "WindowServer's ledger should be readable without root")
        print("ledger: WindowServer graphics \(graphics.resident / 1_048_576) MiB resident, \(graphics.compressed / 1_048_576) MiB compressed")
        XCTAssertGreaterThan(graphics.total, 0)
        XCTAssertNil(ProcessLedger.graphics(pid: 999_999), "a missing process is nil, not zero")
    }
    
    // Compares the ledger with the helper's root-only rusage for the same processes.
    func testLedgerMatchesHelperCounters() throws {
        try XCTSkipUnless(SMCHelper.shared.isInstalled, "helper not installed/approved")
        let helper = try XCTUnwrap(PrivilegedHelper.shared.processStats())
        let ledger = try XCTUnwrap(ProcessLedger.processStats())
        let byPID = Dictionary(ledger.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        print("ledger: \(ledger.count) processes, helper: \(helper.count)")
        var cpuRatios: [Double] = [], memoryRatios: [Double] = []
        for h in helper.sorted(by: { $0.cpuTime > $1.cpuTime }).prefix(12) {
            guard let l = byPID[h.pid] else { continue }
            print(String(format: "compare %-24@ cpu %9.1f / %9.1f s  mem %7.1f / %7.1f MB  names %@ / %@",
                         h.name as NSString, Double(l.cpuTime) / 1e9, Double(h.cpuTime) / 1e9, Double(l.memory) / 1e6, Double(h.memory) / 1e6,
                         l.name as NSString, h.name as NSString))
            if h.cpuTime > 1_000_000_000 { cpuRatios.append(Double(l.cpuTime) / Double(h.cpuTime)) }
            if h.memory > 0 { memoryRatios.append(Double(l.memory) / Double(h.memory)) }
        }
        XCTAssertGreaterThanOrEqual(ledger.count, helper.count - 10, "ledger should see (nearly) every process")
        // The two snapshots are taken moments apart, so a busy process can grow in between;
        // allow one that changed, not a systematic difference.
        XCTAssertLessThanOrEqual(memoryRatios.filter { !(0.9...1.1).contains($0) }.count, 1, "footprint differs: \(memoryRatios)")
        XCTAssertLessThanOrEqual(cpuRatios.filter { !(0.9...1.1).contains($0) }.count, 1, "cpu time differs: \(cpuRatios)")
    }
    
    // A full scan of every process's ledger has to be cheap: the Neural Engine list does it every 2 s.
    func testLedgerScanIsCheap() throws {
        let start = DispatchTime.now().uptimeNanoseconds
        let stats = try XCTUnwrap(ProcessLedger.processStats())
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        let neural = stats.compactMap { ProcessLedger.sample(pid: $0.pid) }.filter { $0.neural > 0 }
        print(String(format: "ledger scan: %d processes in %.1f ms; %d hold Neural Engine memory", stats.count, elapsed, neural.count))
        XCTAssertGreaterThan(stats.count, 100)
        XCTAssertLessThan(elapsed, 500)
    }
    
    // The ledger's cpu_time is labelled ns but counts mach ticks; ProcessLedger converts it. Burn some
    // CPU and check the converted change against the process CPU clock.
    func testLedgerCPUTimeIsNanoseconds() throws {
        func clock() -> UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }
        let ledgerBefore = try XCTUnwrap(ProcessLedger.sample(pid: getpid())).cpuTime
        let clockBefore = clock()
        var x = 0.0
        while clock() - clockBefore < 300_000_000 { for i in 0..<100_000 { x += Double(i) } }
        let clockDelta = Double(clock() - clockBefore)
        let ledgerDelta = Double(try XCTUnwrap(ProcessLedger.sample(pid: getpid())).cpuTime - ledgerBefore)
        print(String(format: "cpu: ledger %.0f ms, clock %.0f ms (%f)", ledgerDelta / 1e6, clockDelta / 1e6, x))
        XCTAssertEqual(ledgerDelta / clockDelta, 1, accuracy: 0.15)
    }
}
