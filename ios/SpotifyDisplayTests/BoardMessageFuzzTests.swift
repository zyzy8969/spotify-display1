import XCTest
@testable import SpotifyDisplay

/// Every reader of what the box says over Bluetooth gets thousands of random and half-broken messages:
/// none may crash, and every value that comes out must be in range (2026-12-11, "product ready by proof").
@MainActor
final class BoardMessageFuzzTests: XCTestCase {
    /// Seeded, so a failure repeats exactly.
    private struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    }

    private static let pieces = ["", ":", "::", ",", "=", "-", "-1", "0", "1", "255", "65535", "99999999999999999999",
                                 "4294967296", "1e9", " ", "\n", "abc", "ß", "🙂", "\u{0}", "NaN", "+3", "0x10",
                                 "new", "hit", "air", "look", "phy", "2M", "dle=251", "int=15.00", "mtu=517"]

    private func randomTail(_ r: inout RNG) -> String {
        var s = ""
        for _ in 0 ..< r.int(12) {
            if r.int(4) == 0 {
                s.append(Character(UnicodeScalar(UInt8(r.int(128)))))
            } else {
                s += Self.pieces[r.int(Self.pieces.count)]
            }
        }
        return s
    }

    func testTransitionStartNeverCrashesAndStaysInRange() {
        var r = RNG(state: 0x9E3779B97F4A7C15)
        for _ in 0 ..< 20_000 {
            let text = TransitionStartEvent.prefix + randomTail(&r)
            if let e = TransitionStartEvent.parse(text) {
                XCTAssert((0...255).contains(e.index), text)
                XCTAssertGreaterThanOrEqual(e.expectedMs, 0, text)
                XCTAssert((25...400).contains(e.speedPercent), text)
            }
        }
        XCTAssertNil(TransitionStartEvent.parse("TRANSITION_START:"))
        XCTAssertNil(TransitionStartEvent.parse("TRANSITION_START:x:1"))
        XCTAssertNil(TransitionStartEvent.parse("TRANSITION_START:99999999999:1"))  // used to crash the mirror
        XCTAssertNil(TransitionStartEvent.parse("TRANSITION_START:-3:1"))
        let ok = TransitionStartEvent.parse("TRANSITION_START:12:345:600:1:200")
        XCTAssertEqual(ok?.index, 12)
        XCTAssertEqual(ok?.speedPercent, 200)
        XCTAssertEqual(ok?.oldBlack, true)
    }

    func testBoardTimesNeverCrashes() {
        var r = RNG(state: 0xD1B54A32D192ED03)
        for _ in 0 ..< 20_000 {
            let kind = ["new ", "hit ", "", "other "][r.int(4)]
            _ = BLEManager.parseBoardTimes("TIMES:" + kind + randomTail(&r))
        }
    }

    func testLinkSummaryNeverCrashes() {
        var r = RNG(state: 0xA0761D6478BD642F)
        for _ in 0 ..< 20_000 {
            let s = BLEManager.linkSummary("LINK:" + randomTail(&r), writeSize: r.int(600))
            XCTAssertFalse(s.isEmpty)
        }
        // Shorter than the "LINK:" prefix it drops.
        XCTAssertFalse(BLEManager.linkSummary("LI", writeSize: 0).isEmpty)
    }
}
