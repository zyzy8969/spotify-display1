import XCTest
@testable import SpotifyDisplay

/// Bugs fixed in the past whose logic can be checked off the device, pinned so they cannot come back.
/// Each test names the commit that fixed it; docs/BUG_REGRESSIONS.md lists every fix and where it is covered.
@MainActor
final class FixedBugRegressionTests: XCTestCase {
    /// 3aa2083: "All off" in the transition picker means no transition, not all of them.
    func testAllOffMeansNoTransition() {
        let everyId = TransitionCatalog.all.map(\.id)
        let mask = TransitionPrefs.mask(disabledRaw: TransitionPrefs.raw(from: Set(everyId)))
        XCTAssertEqual(mask.lo, 0)
        XCTAssertEqual(mask.hi, TransitionPrefs.Mask128.extendedFlag, "only the 1.15 flag bit, no transition")
        for id in everyId { XCTAssertFalse(mask.contains(id)) }
    }

    /// ef3de2c / a7b4a09: every switched-on transition can be picked; switched-off ones never.
    func testMaskHasExactlyTheSwitchedOnTransitions() {
        let ids = TransitionCatalog.all.map(\.id)
        let off = Set(ids.enumerated().filter { $0.offset % 3 == 0 }.map(\.element))
        let mask = TransitionPrefs.mask(disabledRaw: TransitionPrefs.raw(from: off))
        for id in ids { XCTAssertEqual(mask.contains(id), !off.contains(id), "transition \(id)") }
        XCTAssertNotEqual(mask.hi & TransitionPrefs.Mask128.extendedFlag, 0)
    }

    /// Stored choices survive junk (hand-edited or older formats) without crashing or inventing transitions.
    func testDisabledSetIgnoresJunk() {
        XCTAssertEqual(TransitionPrefs.disabledSet(from: "1,, x, 3 ,-, 7"), [1, 3, 7])
        XCTAssertEqual(TransitionPrefs.disabledSet(from: ""), [])
    }

    /// Speeds stay inside the board's range whatever is stored.
    func testSpeedsAreClamped() {
        let s = TransitionSpeeds.parse("1:5,2:999,3:100,bad,4:,5:abc")
        XCTAssertEqual(s[1], TransitionSpeeds.minPercent)
        XCTAssertEqual(s[2], TransitionSpeeds.maxPercent)
        XCTAssertEqual(s[3], 100)
        XCTAssertNil(s[4])
        XCTAssertNil(s[5])
    }

    /// 89a26fb: KB/s is over the time on air, not air + the board's draw.
    func testSpeedIsOverAirTimeOnly() {
        var e = TransferLogEntry(cacheHit: false, transitionName: nil, cacheCheckMs: 50, downloadMs: 100,
                                 convertMs: 20, uploadMs: 2000, totalMs: 2200, outcome: "ok")
        e.bytes = 64 * 1024
        e.airMs = 1000
        XCTAssertEqual(e.kbPerSecond ?? 0, 64, accuracy: 0.001)
        e.airMs = nil
        XCTAssertNil(e.kbPerSecond, "no air time: no figure rather than a wrong one")
        e.airMs = 0
        XCTAssertNil(e.kbPerSecond)
    }

    /// 2026-12-11: a garbled TRANSITION_START with a huge index used to trap converting it to Int32.
    func testHugeTransitionIndexIsIgnored() {
        XCTAssertNil(TransitionStartEvent.parse("TRANSITION_START:99999999999:1:500:0"))
        XCTAssertNotNil(TransitionStartEvent.parse("TRANSITION_START:255:1:0:0"), "255 = none, still valid")
    }
}
