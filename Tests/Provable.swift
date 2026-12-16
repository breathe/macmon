import XCTest
import Kit
@testable import Provable

// The provable module reads only what provable publishes (`provable.status.v2`, its
// docs/reference.md); these use documents of that shape, never a real `.provable/`.
final class ProvableTests: XCTestCase {
    static let document = """
    {"schema":"provable.status.v2","at":"2026-12-09T05:09:13.728Z","level":"failing",
     "reasons":["nixos-home: audit-exposed-ports failed"],
     "machine":{"held":["run 20261209T050227005Z-20671, check clippy, in /tmp/nix-code"],"waiting":[]},
     "repositories":[
      {"folder":"/Users/someone/mac-stats","level":"ok","updated_at":"2026-12-09T04:52:28.835Z",
       "checks":[
        {"check":"build","level":"ok","state":"Succeeded","run":"r1","command":"check","ended":"2026-12-09T04:52:40.000Z"},
        {"check":"idle_cost","level":"ok","state":"NotStarted","cause":{"code":"not_now","summary":"idle_cost could not observe now"},
         "run":"r2","command":"check","ended":"2026-12-09T04:52:31.091Z","every":3600,"due_in_seconds":0,
         "summary":"45.5 M instructions/s, 1.02% CPU, 7.6 wakeups/s","record":"/tmp/r2/steps/03_idle_cost.json"}],
       "takes":[{"input":"provable","level":"ok","commit":"abc","said":"admitted","brings":"2 commits, claiming fix"}],
       "targets":[{"target":"main","level":"ok","commit":"b7cb5fe9cd28ae8598b26d179ade80964ed368ba","at":"2026-12-09T05:40:23.905Z",
                   "followed_by":["macmon"],"deployed_by":[],"behind":[],
                   "waiting":[{"deployment":"macmon","outcome":"not_yet","attempts":540,"since":"2026-12-09T06:18:48.364Z",
                               "why":"provable: the service macmon may not be stopped now, so nothing was replaced: macmon is keeping the Mac awake"}]}],
       "running":[]},
      {"folder":"/Users/someone/nixos-home","level":"failing",
       "checks":[{"check":"audit-exposed-ports","level":"failing","state":"Failed","cause":{"code":"check_failed","summary":"3 undeclared ports"},
                  "why":"3 undeclared ports","failing_since":"2026-12-09T03:00:00.000Z","record":"/tmp/r3/steps/01.json"}],
       "takes":[{"input":"provable","level":"attention","said":"held: the checkout has changes"}],
       "running":[{"run":"r4","command":"due","started":"2026-12-09T05:09:00.000Z","checks":["gc"]}]},
      {"folder":"/Users/someone/gone","level":"attention","unread":"the folder is not there","a_field_from_a_newer_provable":1}]}
    """

    func testDecodesPublishedStatus() throws {
        let status = try JSONDecoder().decode(ProvableStatus.self, from: Data(Self.document.utf8))
        XCTAssertEqual(status.level, "failing")
        XCTAssertEqual(status.repositories?.count, 3)
        XCTAssertEqual(status.failingChecks, 1)
        XCTAssertEqual(status.repositories?.first?.name, "mac-stats")
        let idle = status.repositories?.first?.checks?.last
        XCTAssertEqual(idle?.every, 3600)
        XCTAssertEqual(idle?.cause?.code, "not_now")
        let waiting = try XCTUnwrap(status.repositories?.first?.targets?.first?.waiting?.first)
        XCTAssertEqual(waiting.outcome, "not_yet")
        XCTAssertTrue(TargetRow.waiting(waiting).hasSuffix(": macmon is keeping the Mac awake"), TargetRow.waiting(waiting))
        XCTAssertNotNil(ProvableStatus.date(status.at))
        XCTAssertEqual(Provable.text(status), "1 failing")
        XCTAssertEqual(Provable.color("attention"), .systemOrange)
        // What the popup lists of a repository: what is not ok, and what runs of itself.
        XCTAssertEqual(status.repositories.map { $0.map { ProvablePopupView.shown($0).map(\.check) } }, [["idle_cost"], ["audit-exposed-ports"], []])
    }

    @MainActor
    func testPopupRenders() throws {
        let model = ProvablePopupModel()
        model.status = try JSONDecoder().decode(ProvableStatus.self, from: Data(Self.document.utf8))
        try renderSnapshot(ProvablePopupView(model: model), name: "provable-popup")
    }

    // provable writes the document beside the file and renames it over (the inode changes): the
    // reader sees each one, by watching the folder, and says when there is none.
    func testReaderFollowsEachPublishedDocument() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macmon unit test (provable status published by rename) \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let seen = SeenLevels()
        let reader = StatusReader(folder: folder) { status in seen.append(status?.level ?? "") }
        reader.start()
        defer { reader.stop() }

        func publish(_ level: String) throws {
            let next = folder.appendingPathComponent("status.json.next")
            try Data(#"{"schema":"provable.status.v1","level":"\#(level)","repositories":[]}"#.utf8).write(to: next)
            XCTAssertEqual(rename(next.path, folder.appendingPathComponent("status.json").path), 0)
        }

        XCTAssertTrue(seen.wait(for: [ProvableStatus.unknown]), "no document yet: \(seen.levels)")
        try publish("ok")
        XCTAssertTrue(seen.wait(for: [ProvableStatus.unknown, "ok"]), "first document: \(seen.levels)")
        try publish("failing")
        XCTAssertTrue(seen.wait(for: [ProvableStatus.unknown, "ok", "failing"]), "second document: \(seen.levels)")
    }
}

// The levels the reader delivered, in order (delivered on the main actor).
@MainActor
private final class SeenLevels {
    private(set) var levels: [String] = []

    nonisolated init() {}

    func append(_ level: String) { self.levels.append(level) }

    nonisolated func wait(for expected: [String], within seconds: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if self.ends(with: expected) { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return self.ends(with: expected)
    }

    // The reader first delivers the value it saved last (the test host's own provable module may
    // have read the real status), so what it read here is what came after.
    nonisolated private func ends(with expected: [String]) -> Bool {
        MainActor.assumeIsolated { Array(self.levels.suffix(expected.count)) == expected && self.levels.count <= expected.count + 1 }
    }
}
