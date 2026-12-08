import XCTest
@testable import SpotifyDisplay

/// The packets the box checks byte for byte (BLE_PROTOCOL 1.39).
@MainActor
final class FirmwareUpdateTests: XCTestCase {
    func testBeginPacketIs21BytesWithSizeAndMD5() {
        let image = Data(repeating: 0xAB, count: 0x012345)
        let packet = BLEManager.firmwareBeginPacket(for: image)
        XCTAssertEqual(packet.count, 21)  // the box rejects any other length
        XCTAssertEqual(Array(packet.prefix(5)), [0x01, 0x45, 0x23, 0x01, 0x00])
        XCTAssertEqual(packet.count - 5, 16)
    }

    func testLittleEndianIsFourBytesLowFirst() {
        XCTAssertEqual(Array(BLEManager.littleEndian(0x0A0B0C0D)), [0x0D, 0x0C, 0x0B, 0x0A])
        XCTAssertEqual(Array(BLEManager.littleEndian(0)), [0, 0, 0, 0])
    }
}
