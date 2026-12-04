import XCTest
import UIKit
@testable import SpotifyDisplay

/// Guards the two pieces that break silently: the SD cache key (a change misses, or mixes up, every
/// cover saved on the board) and the RGB565 bytes the display draws (a slip shows wrong colours).
final class CacheKeyAndPackingTests: XCTestCase {
    private var savedDither: String?

    override func setUp() {
        super.setUp()
        savedDither = UserDefaults.standard.string(forKey: DitherMode.storageKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(savedDither, forKey: DitherMode.storageKey)
        super.tearDown()
    }

    func testCacheKeySourceStrings() {
        let url = "https://i.scdn.co/image/x"
        UserDefaults.standard.set(DitherMode.atkinson.rawValue, forKey: DitherMode.storageKey)
        XCTAssertEqual(String.cacheKeySource(albumId: "abc", imageURL: url), "album:abc|c=native")
        XCTAssertEqual(String.cacheKeySource(albumId: nil, imageURL: url), "url:\(url)|c=native")
        XCTAssertEqual(String.cacheKeySource(albumId: "", imageURL: url), "url:\(url)|c=native")

        // The dither picker is gone (2026-11-22): a choice stored by an older build is ignored, so the
        // keys stay Atkinson's and covers already on the card keep hitting.
        UserDefaults.standard.set(DitherMode.bayer.rawValue, forKey: DitherMode.storageKey)
        XCTAssertEqual(String.cacheKeySource(albumId: "abc", imageURL: url), "album:abc|c=native")

        // Per-mode suffixes, should a mode ever be selectable again.
        XCTAssertEqual(DitherMode.atkinson.cacheKeySuffix, "|c=native")
        XCTAssertEqual(DitherMode.bayer.cacheKeySuffix, "|c=native|d=bayer")
        XCTAssertEqual(DitherMode.off.cacheKeySuffix, "|c=native|d=none")
    }

    /// A photo's key is the MD5 of its bytes, so showing the same photo again is a cache hit.
    func testPhotoCacheKeySource() {
        let jpeg = Data("abc".utf8)  // md5("abc") = 900150983cd24fb0d6963f7d28e17f72
        XCTAssertEqual(String.photoCacheKeySource(jpeg: jpeg), "photo:900150983cd24fb0d6963f7d28e17f72|c=native")
    }

    func testMD5DigestMatchesPython() {
        // hashlib.md5(b"abc").hexdigest()
        let hex = "abc".md5Digest.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "900150983cd24fb0d6963f7d28e17f72")
    }

    /// Pure red is exact in RGB565 (0xF800) in the non-JPEG modes, sent little-endian: 0x00, 0xF8.
    /// Atkinson goes through a JPEG first (BLE_PROTOCOL 1.27), which may leave a trace of green.
    func testSolidRedPacksToLittleEndianF800() throws {
        let png = solidPNG(UIColor(red: 1, green: 0, blue: 0, alpha: 1), side: 300)
        let centre = (120 * 240 + 120) * 2  // clear of resize effects at the edges
        for mode in DitherMode.allCases {
            let out = try ImageProcessor.convertToRGB565(imageData: png, dither: mode)
            XCTAssertEqual(out.count, 115_200, "\(mode)")
            let c = UInt16(out[centre]) | UInt16(out[centre + 1]) << 8
            if mode == .atkinson {
                XCTAssertEqual(c >> 11, 31, "red")
                XCTAssertLessThanOrEqual((c >> 5) & 0x3F, 1, "green")
                XCTAssertEqual(c & 0x1F, 0, "blue")
            } else {
                XCTAssertEqual(c, 0xF800, "\(mode)")
            }
        }
    }

    /// Atkinson covers keep the JPEG they were made from, for the 1.27 transfer.
    func testAtkinsonFrameHasItsJPEG() throws {
        let png = solidPNG(UIColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1), side: 300)
        let frame = try ImageProcessor.convertToRGB565(imageData: png, dither: .atkinson)
        let jpeg = try XCTUnwrap(JPEGSidecar.jpeg(for: frame))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])  // JPEG SOI
        XCTAssertLessThan(jpeg.count, 115_200)
    }

    /// The board's dither (shared core): solid colours exact, same input gives the same bytes.
    func testSharedAtkinsonDither() {
        func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] {
            var px = [UInt8](repeating: 255, count: 240 * 240 * 4)
            for i in 0..<(240 * 240) { px[i * 4] = r; px[i * 4 + 1] = g; px[i * 4 + 2] = b }
            return px
        }
        let red = ImageProcessor.ditherAtkinsonShared(rgba: solid(255, 0, 0))
        XCTAssertEqual(red.count, 115_200)
        XCTAssertTrue(stride(from: 0, to: red.count, by: 2).allSatisfy { red[$0] == 0x00 && red[$0 + 1] == 0xF8 })
        let white = ImageProcessor.ditherAtkinsonShared(rgba: solid(255, 255, 255))
        XCTAssertTrue(white.allSatisfy { $0 == 0xFF })
        let black = ImageProcessor.ditherAtkinsonShared(rgba: solid(0, 0, 0))
        XCTAssertTrue(black.allSatisfy { $0 == 0x00 })
        var ramp = solid(0, 100, 200)
        for y in 0..<240 { for x in 0..<240 { ramp[(y * 240 + x) * 4] = UInt8(x * 255 / 239) } }
        XCTAssertEqual(ImageProcessor.ditherAtkinsonShared(rgba: ramp), ImageProcessor.ditherAtkinsonShared(rgba: ramp))
    }

    private func solidPNG(_ color: UIColor, side: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.preferredRange = .standard  // plain sRGB, no wide-colour surprises
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
}
