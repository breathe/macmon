import Foundation
import Darwin
import Synchronization
import Kit

// `macmon trace --root PID --out FILE`: provable's observer (`provable prove --observer`; its
// crates/provable_cli/src/observe.rs). The helper follows PID and everything descended from it
// through the kernel's trace and writes what they do to FILE as JSON lines (SMC/Helper/watch.swift).
//
// Standard input is the lease: each `{"renew":true}` line moves the helper's backstop an hour on,
// and when it closes (the run ended, or provable died) the watch stops, its last line is written
// and this exits. SIGTERM and SIGINT end it the same way. If the helper goes away first, this
// writes the last line itself, saying the watch died.
enum TraceCommand {
    static func run(_ arguments: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        // --under DIR, any number: folders whose programs are followed however they were started.
        let under = arguments.indices.filter { arguments[$0] == "--under" && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
        // --looks: also a `look` line for each file asked about and not opened (stat, access, ...).
        let looks = arguments.contains("--looks")
        guard let root = value("--root").flatMap(Int32.init), let out = value("--out") else {
            FileHandle.standardError.write(Data("usage: macmon trace --root PID --out FILE [--under DIR ...] [--looks]\n".utf8))
            return 64
        }
        let fd = open(out, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            FileHandle.standardError.write(Data("macmon trace: \(out): \(String(cString: strerror(errno)))\n".utf8))
            return 1
        }
        signal(SIGPIPE, SIG_IGN)
        let lease = Lease(fd: fd, from: Lease.now())
        let helper = PrivilegedHelper.shared
        helper.onDrop { lease.end(died: true) }

        switch helper.watch(root: root, under: under, looks: looks, output: FileHandle(fileDescriptor: fd, closeOnDealloc: false)) {
        case .none:
            lease.write("{\"kind\":\"observer\",\"name\":\"macmon\",\"ready\":false,\"why\":\"the privileged helper did not answer\"}")
            return 1
        case .some(.some(let why)):
            FileHandle.standardError.write(Data("macmon trace: \(why)\n".utf8))
            return 1
        case .some(.none):
            break
        }

        for name in [SIGTERM, SIGINT] {
            signal(name, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: name, queue: .global())
            source.setEventHandler { lease.end(died: false) }
            source.resume()
            lease.keep(source)
        }
        while let line = readLine(strippingNewline: true) {
            if line.contains("\"renew\"") { _ = helper.renewWatch() }
        }
        lease.end(died: false)
        return 0
    }
}

// Ends the watch once, however that comes about, and exits.
nonisolated private final class Lease: Sendable {
    private let fd: Int32
    private let from: Int64
    private let ended = Mutex(false)
    private let sources = Mutex<[any DispatchSourceSignal]>([])

    init(fd: Int32, from: Int64) {
        self.fd = fd
        self.from = from
    }

    static func now() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    func keep(_ source: any DispatchSourceSignal) { self.sources.withLock { $0.append(source) } }

    func write(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(self.fd, $0.baseAddress, $0.count) }
    }

    // `died`: the helper's connection went, so its last line may never come; write one here. A
    // watch that already ended (its backstop) wrote its own, and stopping it answers false.
    func end(died: Bool) {
        guard self.ended.withLock({ ended in defer { ended = true }; return !ended }) else { return }
        if died || PrivilegedHelper.shared.stopWatching() == nil {
            self.write("{\"kind\":\"observed\",\"from_ms\":\(self.from),\"to_ms\":\(Lease.now()),\"events\":0,\"ended\":\"died\"}")
        }
        exit(died ? 3 : 0)
    }
}
