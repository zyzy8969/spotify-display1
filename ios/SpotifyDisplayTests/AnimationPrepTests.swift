import XCTest
import CoreGraphics
@testable import SpotifyDisplay

/// The BLE 1.25 animation payload: what the board inflates and plays.
final class AnimationPrepTests: XCTestCase {
    /// Frames built by hand: pre-1.31 size. `build` makes `KeychainAnimation.newSide` (240) frames.
    private let side = 120
    private let built = KeychainAnimation.newSide

    private func solidFrame(_ v: UInt16) -> Data {
        var d = Data(capacity: side * side * 2)
        for _ in 0..<(side * side) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8(v >> 8))
        }
        return d
    }

    func testRawPayloadIsDelaysThenFrames() {
        let a = KeychainAnimation(frames: [solidFrame(0x1234), solidFrame(0xABCD)],
                                  delaysMs: [100, 2000], posterJPEG: Data())
        let raw = a.rawPayload
        // Must match the firmware's check: count * 2 + count * side * side * 2.
        XCTAssertEqual(raw.count, 2 * 2 + 2 * side * side * 2)
        XCTAssertEqual(Array(raw.prefix(4)), [100, 0, 0xD0, 0x07])  // 100, 2000 as u16 LE
        XCTAssertEqual(raw[4], 0x34)
        XCTAssertEqual(raw[5], 0x12)
        XCTAssertEqual(raw[4 + side * side * 2], 0xCD)
        XCTAssertEqual(raw[5 + side * side * 2], 0xAB)
    }

    func testFirstFrameIsDoubledToFullSize() {
        var f = solidFrame(0)
        // Pixel (1, 0) of the 120 frame -> pixels (2..3, 0..1) of the 240 frame.
        f[2] = 0xEF
        f[3] = 0xBE
        let a = KeychainAnimation(frames: [f], delaysMs: [100], posterJPEG: Data())
        let full = a.firstFrame240
        XCTAssertEqual(full.count, 240 * 240 * 2)
        for (x, y) in [(2, 0), (3, 0), (2, 1), (3, 1)] {
            let i = (y * 240 + x) * 2
            XCTAssertEqual(full[i], 0xEF, "(\(x),\(y))")
            XCTAssertEqual(full[i + 1], 0xBE, "(\(x),\(y))")
        }
        XCTAssertEqual(full[(0 * 240 + 4) * 2], 0)
    }

    func testSamplingKeepsAtMostMax() {
        XCTAssertEqual(AnimationPrep.sampleIndices(count: 10, max: 48), Array(0..<10))
        let picks = AnimationPrep.sampleIndices(count: 100, max: 48)
        XCTAssertEqual(picks.count, 48)
        XCTAssertEqual(picks.first, 0)
        XCTAssertEqual(picks, picks.sorted())
        XCTAssertEqual(Set(picks).count, 48)
    }

    func testPackRoundsToNearest565() {
        // White, black, pure red, mid grey.
        let rgba: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 255, 255, 0, 0, 255, 128, 128, 128, 255]
        let d = AnimationPrep.packRGB565(rgba, pixels: 4)
        func px(_ i: Int) -> UInt16 { UInt16(d[i * 2]) | UInt16(d[i * 2 + 1]) << 8 }
        XCTAssertEqual(px(0), 0xFFFF)
        XCTAssertEqual(px(1), 0x0000)
        XCTAssertEqual(px(2), 0xF800)
        XCTAssertEqual(px(3), UInt16(16 << 11 | 32 << 5 | 16))
    }

    func testBuildMakesHalfResFramesWithDelayFloor() throws {
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try XCTUnwrap(ctx.makeImage())
        let a = try XCTUnwrap(AnimationPrep.build([
            .init(image: image, ms: 5),
            .init(image: image, ms: 120),
        ]))
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(a.frames[0].count, built * built * 2)
        XCTAssertEqual(a.side, 240)
        XCTAssertEqual(a.delaysMs, [UInt16(KeychainAnimation.minDelayMs), 120])
        XCTAssertEqual(UInt16(a.frames[0][0]) | UInt16(a.frames[0][1]) << 8, 0x001F)  // blue
        XCTAssertFalse(a.posterJPEG.isEmpty)
    }

    /// The app's cover keeps each frame about as long as the keychain does.
    func testRepeatPlanKeepsFrameTiming() {
        let plan = KeychainAnimation.repeatPlan(delaysMs: [100, 200, 50])
        XCTAssertEqual(plan.unitMs, 50)
        XCTAssertEqual(plan.repeats, [2, 4, 1])
        // A long GIF gets a coarser unit instead of thousands of slots.
        let long = KeychainAnimation.repeatPlan(delaysMs: Array(repeating: 40, count: 48) + [5000], maxSlots: 240)
        XCTAssertLessThanOrEqual(long.repeats.reduce(0, +), 260)
        XCTAssertTrue(long.repeats.allSatisfy { $0 >= 1 })
    }

    func testPreviewImageAnimates() throws {
        let a = KeychainAnimation(frames: [solidFrame(0xF800), solidFrame(0x001F)],
                                  delaysMs: [100, 300], posterJPEG: Data())
        let image = try XCTUnwrap(a.previewImage())
        XCTAssertEqual(image.images?.count, 4)  // 1 + 3 slots of 100 ms
        XCTAssertEqual(image.duration, 0.4, accuracy: 0.001)
    }

    /// GIF frames use the fixed Bayer pattern: black and white stay pure, a mid grey mixes neighbouring
    /// 565 levels, and the same picture always gives the same bytes (no frame-to-frame crawl).
    func testBayerKeepsExtremesAndIsStable() {
        let side = 8
        func solid(_ v: UInt8) -> [UInt8] { (0..<(side * side)).flatMap { _ in [v, v, v, 255] } }
        func px(_ d: Data, _ i: Int) -> UInt16 { UInt16(d[i * 2]) | UInt16(d[i * 2 + 1]) << 8 }
        let white = AnimationPrep.packRGB565Bayer(solid(255), side: side)
        let black = AnimationPrep.packRGB565Bayer(solid(0), side: side)
        XCTAssertTrue((0..<(side * side)).allSatisfy { px(white, $0) == 0xFFFF })
        XCTAssertTrue((0..<(side * side)).allSatisfy { px(black, $0) == 0x0000 })
        let grey = AnimationPrep.packRGB565Bayer(solid(130), side: side)
        XCTAssertGreaterThan(Set((0..<(side * side)).map { px(grey, $0) }).count, 1)
        XCTAssertEqual(grey, AnimationPrep.packRGB565Bayer(solid(130), side: side))
    }

    /// A video GIF saved in Recent comes back exactly as it was sent.
    func testSavedAnimationRoundTrip() throws {
        let a = KeychainAnimation(frames: [solidFrame(0x1234), solidFrame(0xBEEF), solidFrame(0x0F0F)],
                                  delaysMs: [80, 120, 2000], posterJPEG: Data([1, 2, 3]))
        let b = try XCTUnwrap(KeychainAnimation(raw: a.rawPayload, count: 3, posterJPEG: a.posterJPEG))
        XCTAssertEqual(b.delaysMs, a.delaysMs)
        XCTAssertEqual(b.frames, a.frames)
        XCTAssertEqual(b.rawPayload, a.rawPayload)
        XCTAssertNil(KeychainAnimation(raw: a.rawPayload, count: 2, posterJPEG: Data()))  // wrong count
    }

    /// Recent GIFs over the cap drop the oldest unstarred one first; starred ones stay.
    func testTrimKeepsStarred() {
        struct G { let id: Int; let star: Bool }
        let items = (0..<5).map { G(id: $0, star: $0 == 4 || $0 == 3) }  // newest first; 3 and 4 starred
        let (kept, dropped) = PhotoLibraryTrim.trimmed(items, cap: 3, isFavorite: { $0.star })
        XCTAssertEqual(kept.map(\.id), [0, 3, 4])
        XCTAssertEqual(dropped.map(\.id), [2, 1])
    }

    /// 1.31: the frame cap fits the board's (ANIM_MAX_FRAMES 192) and the header's u32 raw size; a 120 px GIF
    /// saved before 1.31 (at most 72 frames) still fits its 2 MiB of decoded frames.
    func testFrameCapsFitTheBoard() {
        XCTAssertLessThanOrEqual(KeychainAnimation.maxFrames, 192)
        let raw240 = KeychainAnimation.maxFrames * 2 + KeychainAnimation.maxFrames * 240 * 240 * 2
        XCTAssertLessThan(raw240, Int(UInt32.max))
        XCTAssertLessThanOrEqual(72 * 2 + 72 * side * side * 2, 2 * 1024 * 1024)
    }

    /// 1.31: a saved 240 px GIF keeps only its delta JPEGs; rebuilding the frames from them gives the same
    /// frames `build` made.
    func testRebuildFromDeltaPayload() throws {
        func frame(_ at: Int) throws -> CGImage {
            try image { ctx in
                ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: self.side, height: self.side))
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
                ctx.fill(CGRect(x: at, y: 40, width: 16, height: 16))
            }
        }
        let a = try XCTUnwrap(AnimationPrep.build([.init(image: try frame(10), ms: 100),
                                                   .init(image: try frame(10), ms: 80),
                                                   .init(image: try frame(40), ms: 100)]))
        let p = try XCTUnwrap(a.deltaPayload)
        let b = try XCTUnwrap(KeychainAnimation(deltaPayload: p, count: a.count, posterJPEG: Data()))
        XCTAssertEqual(b.side, 240)
        XCTAssertEqual(b.delaysMs, a.delaysMs)
        XCTAssertEqual(b.frames, a.frames)
        XCTAssertEqual(b.deltaPayload, p)
    }

    // MARK: 1.27 JPEG frames

    /// The board's Bayer code (shared core) gives exactly the bytes the app's Swift Bayer always gave.
    func testSharedBayerMatchesSwiftBayer() {
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        var seed: UInt32 = 12345
        for i in 0..<(side * side) {
            for c in 0..<3 {
                seed = seed &* 1_103_515_245 &+ 12345
                rgba[i * 4 + c] = UInt8(truncatingIfNeeded: seed >> 16)
            }
        }
        rgba[0] = 255; rgba[1] = 255; rgba[2] = 255  // the clamp at the top
        XCTAssertEqual(AnimationPrep.ditherBayerShared(rgba, side: side),
                       AnimationPrep.packRGB565Bayer(rgba, side: side))
    }

    /// The JPEG transfer body: delays, lengths, JPEGs, and it reads back to the same frames.
    func testJPEGPayloadRoundTrip() throws {
        let j1 = Data([0xFF, 0xD8, 1, 2, 3]), j2 = Data([0xFF, 0xD8, 9])
        let a = KeychainAnimation(frames: [solidFrame(1), solidFrame(2)], delaysMs: [100, 2000],
                                  posterJPEG: Data(), jpegFrames: [j1, j2])
        let p = try XCTUnwrap(a.jpegPayload)
        XCTAssertEqual(p.count, 2 * 2 + 2 * 4 + j1.count + j2.count)
        XCTAssertEqual(Array(p.prefix(12)), [100, 0, 0xD0, 0x07, 5, 0, 0, 0, 3, 0, 0, 0])
        XCTAssertEqual(KeychainAnimation.jpegFrames(fromPayload: p, count: 2), [j1, j2])
        XCTAssertNil(KeychainAnimation.jpegFrames(fromPayload: p.dropLast(), count: 2))
        XCTAssertNil(KeychainAnimation(frames: [solidFrame(1)], delaysMs: [100], posterJPEG: Data()).jpegPayload)
    }

    /// A built GIF carries one JPEG per frame, each a real 120x120 JPEG.
    func testBuiltAnimationHasJPEGFrames() throws {
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.3, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try XCTUnwrap(ctx.makeImage())
        let a = try XCTUnwrap(AnimationPrep.build([.init(image: image, ms: 100), .init(image: image, ms: 100)]))
        let jpegs = try XCTUnwrap(a.jpegFrames)
        XCTAssertEqual(jpegs.count, 2)
        XCTAssertEqual(Array(jpegs[0].prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(a.frames[0].count, built * built * 2)
        // Two identical frames: the second is sent as "unchanged" (1.28), so only the delta body exists.
        XCTAssertEqual(a.jpegRects?[1], .unchanged)
        XCTAssertNil(a.jpegPayload)
        XCTAssertLessThan(try XCTUnwrap(a.deltaPayload).count, a.rawPayload.count)
    }

    // MARK: 1.28 delta frames

    private func image(_ fill: (CGContext) -> Void) throws -> CGImage {
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        fill(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    /// The delta body: delays, then x/y/w/h + length per frame, then the JPEGs; reads back the same.
    func testDeltaPayloadRoundTrip() throws {
        let j1 = Data([0xFF, 0xD8, 1, 2]), j3 = Data([0xFF, 0xD8, 7])
        let rects: [KeychainAnimation.DeltaRect] = [.whole(side), .unchanged, .init(x: 8, y: 16, w: 24, h: 8)]
        let a = KeychainAnimation(frames: [solidFrame(1), solidFrame(1), solidFrame(2)], delaysMs: [100, 100, 50],
                                  posterJPEG: Data(), jpegFrames: [j1, Data(), j3], jpegRects: rects)
        let p = try XCTUnwrap(a.deltaPayload)
        XCTAssertEqual(p.count, 3 * 10 + j1.count + j3.count)
        XCTAssertEqual(Array(p[6..<14]), [0, 0, UInt8(side), UInt8(side), 4, 0, 0, 0])
        XCTAssertEqual(Array(p[14..<22]), [0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(p[22..<30]), [8, 16, 24, 8, 3, 0, 0, 0])
        let back = try XCTUnwrap(KeychainAnimation.deltaFrames(fromPayload: p, count: 3))
        XCTAssertEqual(back.jpegs, [j1, Data(), j3])
        XCTAssertEqual(back.rects, rects)
        XCTAssertNil(a.jpegPayload)  // part-frames can't go as 1.27 whole JPEGs
    }

    /// Only the blocks that changed are sent; an identical frame sends nothing; a big change sends it whole.
    func testChangedRect() {
        let n = side * side * 4
        let old = [UInt8](repeating: 100, count: n)
        XCTAssertEqual(AnimationPrep.changedRect(old, old, side: side), .unchanged)
        var small = old
        for y in 20..<30 { for x in 50..<53 { small[(y * side + x) * 4] = 250 } }
        XCTAssertEqual(AnimationPrep.changedRect(small, old, side: side), .init(x: 48, y: 16, w: 8, h: 16))
        var noise = old
        for i in stride(from: 0, to: n, by: 4) { noise[i] = 102 }  // tiny change everywhere: not sent
        XCTAssertEqual(AnimationPrep.changedRect(noise, old, side: side), .unchanged)
        let all = [UInt8](repeating: 200, count: n)
        XCTAssertEqual(AnimationPrep.changedRect(all, old, side: side), .whole(side))
    }

    /// A GIF where only a small square moves: later frames are part-frames, and outside the part the frame
    /// is the one before, exactly.
    func testBuildSendsOnlyTheChangedPart() throws {
        func frame(_ at: Int) throws -> CGImage {
            try image { ctx in
                ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: self.side, height: self.side))
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
                ctx.fill(CGRect(x: at, y: 40, width: 16, height: 16))
            }
        }
        let a = try XCTUnwrap(AnimationPrep.build([.init(image: try frame(10), ms: 100),
                                                   .init(image: try frame(10), ms: 100),
                                                   .init(image: try frame(30), ms: 100)]))
        let rects = try XCTUnwrap(a.jpegRects)
        XCTAssertEqual(rects[0], .whole(built))
        XCTAssertEqual(rects[1], .unchanged)
        XCTAssertEqual(a.frames[1], a.frames[0])
        let r = rects[2]
        XCTAssertFalse(r.isWhole(built))
        XCTAssertGreaterThan(r.w, 0)
        for y in 0..<built where y < Int(r.y) || y >= Int(r.y) + Int(r.h) {
            let o = y * built * 2
            XCTAssertEqual(a.frames[2][o..<(o + built * 2)], a.frames[0][o..<(o + built * 2)], "row \(y)")
        }
        XCTAssertNotNil(a.deltaPayload)
    }

    /// The patch dither over the whole frame is the plain one (same pattern, frame coordinates).
    func testBayerRectMatchesWhole() {
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        for i in 0..<(side * side) { rgba[i * 4] = UInt8(i % 251); rgba[i * 4 + 1] = UInt8((i * 7) % 253) }
        var frame = Data(count: side * side * 2)
        AnimationPrep.ditherBayerRect(rgba, width: side, height: side, x: 0, y: 0, into: &frame, side: side)
        XCTAssertEqual(frame, AnimationPrep.ditherBayerShared(rgba, side: side))
    }
}
