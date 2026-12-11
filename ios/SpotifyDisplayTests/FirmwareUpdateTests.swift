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

    /// 1.44: signed begin = 21 bytes + firmware.sig (build u32 LE + r || s) = 89; the box accepts only 21 or 89.
    func testSignedBeginPacketIs89BytesWithBuildAndSignature() {
        let image = Data(repeating: 0x5A, count: 1000)
        var sig = Data(BLEManager.littleEndian(0x6512_3456))
        sig.append(Data((0..<64).map { UInt8($0) }))
        let packet = BLEManager.firmwareBeginPacket(for: image, signature: sig)
        XCTAssertEqual(packet.count, 89)
        XCTAssertEqual(packet.prefix(21), BLEManager.firmwareBeginPacket(for: image))
        XCTAssertEqual(Array(packet[21..<25]), [0x56, 0x34, 0x12, 0x65])
        XCTAssertEqual(Array(packet[25...]), Array(0..<64).map { UInt8($0) })
        // A signature file of the wrong size is never sent as a half-signed begin.
        XCTAssertEqual(BLEManager.firmwareBeginPacket(for: image, signature: Data(count: 10)).count, 21)
    }

    func testSignatureFileMustNameTheBundledBuild() {
        var sig = Data(BLEManager.littleEndian(1_765_400_000))
        sig.append(Data(count: 64))
        XCTAssertTrue(BLEManager.firmwareSignatureValid(sig, build: 1_765_400_000))
        XCTAssertFalse(BLEManager.firmwareSignatureValid(sig, build: 1_765_400_001))
        XCTAssertFalse(BLEManager.firmwareSignatureValid(sig.prefix(67), build: 1_765_400_000))
    }

    func testLittleEndianIsFourBytesLowFirst() {
        XCTAssertEqual(Array(BLEManager.littleEndian(0x0A0B0C0D)), [0x0D, 0x0C, 0x0B, 0x0A])
        XCTAssertEqual(Array(BLEManager.littleEndian(0)), [0, 0, 0, 0])
    }
}
