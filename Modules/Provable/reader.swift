import Foundation
import Kit
import Synchronization

// Reads the status provable publishes (`<cache>/status.json`, `<cache>` being
// `$XDG_CACHE_HOME/provable`, else `~/.cache/provable`) whenever provable rewrites it. provable
// writes it beside the file and renames it over, so this watches the folder, not the file (a
// source on the old file would see nothing more). No timer: it reads once when started, then only
// when the folder changes, and only when the file itself did (its inode, size and time). Paused
// while the Mac is idle, like every reader; started again, it reads at once.
nonisolated internal final class StatusReader: Reader<ProvableStatus>, @unchecked Sendable {
    // @unchecked Sendable: mutable state is in `state`; `folder` and `queue` are set once.
    private struct Stamp: Equatable {
        var inode: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int
    }
    private struct State {
        var source: (any DispatchSourceFileSystemObject)?
        var last: Stamp?
        var pending = false
    }
    private let state = Mutex(State())
    private let folder: URL
    private let queue = DispatchQueue(label: "net.breatheoften.macstats.Provable.StatusReader")

    static var defaultFolder: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg).appendingPathComponent("provable")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/provable")
    }

    var file: URL { self.folder.appendingPathComponent("status.json") }

    init(folder: URL, callback: @escaping @MainActor @Sendable (ProvableStatus?) -> Void) {
        self.folder = folder
        super.init(.provable, callback: callback)
    }

    deinit {
        self.state.withLock { $0.source }?.cancel()
    }

    // Not the shared timer: the folder's changes drive it.
    override func start() {
        self.watch()
        self.queue.async { self.read() }
    }

    override func pause() {
        self.unwatch()
    }

    override func stop() {
        self.unwatch()
        self.state.withLock { $0.last = nil }
    }

    private func watch() {
        let fd = open(self.folder.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: self.queue)
        source.setEventHandler { [weak self] in self?.changed() }
        source.setCancelHandler { close(fd) }
        let old: (any DispatchSourceFileSystemObject)? = self.state.withLock {
            defer { $0.source = source }
            return $0.source
        }
        old?.cancel()
        source.resume()
    }

    private func unwatch() {
        let source: (any DispatchSourceFileSystemObject)? = self.state.withLock {
            defer { $0.source = nil }
            return $0.source
        }
        source?.cancel()
    }

    // A rename lands as a few events at once (the new file, then the rename): read once after them.
    private func changed() {
        let schedule = self.state.withLock { state -> Bool in
            guard !state.pending else { return false }
            state.pending = true
            return true
        }
        guard schedule else { return }
        self.queue.asyncAfter(deadline: .now() + .milliseconds(200)) {
            self.state.withLock { $0.pending = false }
            self.read()
        }
    }

    override func read() {
        var info = stat()
        guard stat(self.file.path, &info) == 0 else {
            let first = self.state.withLock { state -> Bool in
                defer { state.last = Stamp(inode: 0, size: -1, seconds: 0, nanoseconds: 0) }
                return state.last?.size != -1
            }
            if first { self.callback(.unread("provable has not published its status here yet")) }
            return
        }
        let stamp = Stamp(inode: UInt64(info.st_ino), size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        let unchanged = self.state.withLock { state -> Bool in
            defer { state.last = stamp }
            return state.last == stamp
        }
        guard !unchanged else { return }

        guard let data = try? Data(contentsOf: self.file) else {
            self.callback(.unread("provable's status could not be read"))
            return
        }
        guard let status = try? JSONDecoder().decode(ProvableStatus.self, from: data) else {
            self.callback(.unread("provable's status is not in a form this macmon reads"))
            return
        }
        self.callback(status)
    }
}
