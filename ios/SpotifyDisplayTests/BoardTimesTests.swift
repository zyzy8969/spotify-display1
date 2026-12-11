import XCTest
@testable import SpotifyDisplay

/// BLE 1.42 `TIMES:` step times from the board.
final class BoardTimesTests: XCTestCase {
    func testNewCover() {
        let t = BLEManager.parseBoardTimes("TIMES:new air=412,wait=3,dec=88,dith=61,draw=640,save=390,bytes=31544")
        XCTAssertEqual(t?.hit, false)
        XCTAssertEqual(t?.values["air"], 412)
        XCTAssertEqual(t?.values["save"], 390)
        XCTAssertEqual(t?.values["bytes"], 31544)
    }

    func testCardHit() {
        let t = BLEManager.parseBoardTimes("TIMES:hit look=0,load=96,draw=610")
        XCTAssertEqual(t?.hit, true)
        XCTAssertEqual(t?.values, ["look": 0, "load": 96, "draw": 610])
    }

    func testUnknownKeysKeptAndJunkIgnored() {
        let t = BLEManager.parseBoardTimes("TIMES:hit look=1,future=7,bad=x")
        XCTAssertEqual(t?.values, ["look": 1, "future": 7])
    }

    func testNotTimes() {
        XCTAssertNil(BLEManager.parseBoardTimes("CACHE_HIT_MS:700"))
        XCTAssertNil(BLEManager.parseBoardTimes("TIMES:other a=1"))
        XCTAssertNil(BLEManager.parseBoardTimes("TIMES:new"))
    }
}
