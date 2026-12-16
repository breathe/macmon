import XCTest
import IOKit.pwr_mgt
import Kit

// Keep-awake holds exactly the request its mode names, and nothing once off.
final class KeepAwakeTests: XCTestCase {
    private func ownRequests() -> [String] {
        var byProcess: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
              let all = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return (all[NSNumber(value: getpid())] ?? []).compactMap { $0[kIOPMAssertionTypeKey] as? String }
    }

    func testModesHoldOnlyTheirRequest() {
        let keepAwake = KeepAwake.shared
        defer { keepAwake.set(.off) }

        keepAwake.set(.system)
        XCTAssertEqual(keepAwake.mode, .system)
        XCTAssertTrue(self.ownRequests().contains(kIOPMAssertionTypePreventUserIdleSystemSleep as String))
        XCTAssertFalse(self.ownRequests().contains(kIOPMAssertionTypePreventUserIdleDisplaySleep as String))

        keepAwake.set(.screen, for: 3_600)
        XCTAssertNotNil(keepAwake.until)
        XCTAssertTrue(self.ownRequests().contains(kIOPMAssertionTypePreventUserIdleDisplaySleep as String))
        XCTAssertFalse(self.ownRequests().contains(kIOPMAssertionTypePreventUserIdleSystemSleep as String), "switching modes drops the old request")

        keepAwake.set(.off)
        XCTAssertNil(keepAwake.until)
        let left = self.ownRequests().filter { $0.hasPrefix("PreventUserIdle") }
        XCTAssertTrue(left.isEmpty, "requests left after off: \(left)")
    }

    func testEndsOnTime() {
        let keepAwake = KeepAwake.shared
        keepAwake.set(.system, for: 0.5)
        let ended = expectation(description: "turned off")
        let observer = NotificationCenter.default.addObserver(forName: KeepAwake.changed, object: nil, queue: nil) { _ in
            if KeepAwake.shared.mode == .off { ended.fulfill() }
        }
        wait(for: [ended], timeout: 3)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertEqual(keepAwake.mode, .off)
    }

    // A mode kept by a SIGTERM comes back at the next launch only when that is soon after, and
    // with what was left of its time.
    func testRelaunchPutsBackARecentMode() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func kept(_ json: String) -> (KeepAwake.Mode, TimeInterval?)? { KeepAwake.resumption(Data(json.utf8), now: now) }

        let forever = try XCTUnwrap(kept(#"{"mode":"dark","stopped":999990}"#))
        XCTAssertEqual(forever.0, .dark)
        XCTAssertNil(forever.1, "until turned off stays so")

        let timed = try XCTUnwrap(kept(#"{"mode":"system","stopped":999990,"until":1003600}"#))
        XCTAssertEqual(timed.0, .system)
        XCTAssertEqual(timed.1, 3_600)

        XCTAssertNil(kept(#"{"mode":"system","stopped":999000,"until":1003600}"#)?.0, "stopped over \(KeepAwake.resumeWithin) s ago")
        XCTAssertNil(kept(#"{"mode":"system","stopped":999990,"until":999999}"#)?.0, "its time ran out")
        XCTAssertNil(kept(#"{"mode":"off","stopped":999990}"#)?.0)
        XCTAssertNil(kept(#"{"mode":"system","stopped":1000100}"#)?.0, "a stop in the future (clock change)")
        XCTAssertNil(kept("not json")?.0)
    }
}
