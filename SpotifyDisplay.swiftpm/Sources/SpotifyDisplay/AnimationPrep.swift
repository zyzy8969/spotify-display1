import UIKit
import ImageIO
import AVFoundation
#if canImport(TransitionsCore)
import TransitionsCore
#endif

/// A GIF or video clip as the keychain plays it (BLE_PROTOCOL 1.25): up to `maxFrames` frames of
/// `side` x `side` RGB565 LE, each with its own delay. New GIFs are full size, 240 x 240 (BLE_PROTOCOL 1.31,
/// owner 2026-12-04: "make gifs 240 x 240 and longer"); ones saved before are 120 x 120, drawn doubled.
struct KeychainAnimation {
    /// The size new GIFs are made at. A saved GIF keeps its own (`side`).
    static let newSide = 240
    /// The board's frame cap (ANIM_MAX_FRAMES, 1.31): 12.8 s of video at 15 fps, a 15 s clip at ~12.8 fps
    /// (was 72 at 120 px, what fit the board's 2 MiB of decoded frames).
    static let maxFrames = 192
    /// The board's limit for a deflated or 120 px transfer (ANIM_MAX_RAW).
    static let maxPackedBytes = 2 * 1024 * 1024
    /// The board's limit for a 240 px JPEG GIF (ANIM_MAX_PACKED, 1.31): it keeps only the JPEGs.
    static let maxPackedBytes240 = 4608 * 1024

    /// 120 or 240, from the frames' size.
    var side: Int { Self.side(frameBytes: frames.first?.count ?? 0) }
    static func side(frameBytes: Int) -> Int { frameBytes == 240 * 240 * 2 ? 240 : 120 }
    /// The board's own floor (ANIM_MIN_DELAY_MS).
    static let minDelayMs = 30

    /// Each `side * side * 2` bytes.
    let frames: [Data]
    let delaysMs: [UInt16]
    /// First frame, 480 x 480 JPEG, for the app's card.
    let posterJPEG: Data
    /// BLE_PROTOCOL 1.27: each frame as the `side` x `side` JPEG it was made from (`frames[i]` is that
    /// JPEG decoded and Bayer-dithered with the board's own code). Nil for GIFs saved before 1.27.
    var jpegFrames: [Data]? = nil
    /// BLE_PROTOCOL 1.28 delta frames: the part of the frame `jpegFrames[i]` covers (w = 0: the frame is the
    /// one before, unchanged, and its JPEG is empty). Nil = every JPEG is a whole frame.
    var jpegRects: [DeltaRect]? = nil
    /// Made from the owner's own video: the keychain may keep it on its SD card (1.28 GIF cache). Never for
    /// GIPHY GIFs (GIPHY's terms: no stored copies).
    var keepOnKeychain = false

    /// Where a delta frame's JPEG goes, in frame pixels.
    struct DeltaRect: Equatable {
        var x: UInt8, y: UInt8, w: UInt8, h: UInt8
        static func whole(_ side: Int) -> DeltaRect { DeltaRect(x: 0, y: 0, w: UInt8(side), h: UInt8(side)) }
        static let unchanged = DeltaRect(x: 0, y: 0, w: 0, h: 0)
        func isWhole(_ side: Int) -> Bool { self == .whole(side) }
    }

    var count: Int { frames.count }

    /// What goes over the air to a board that said `CAPS:animjpeg` (1.27): every delay (u16 LE), every
    /// JPEG's length (u32 LE), then the JPEGs. The board decodes and dithers them into `rawPayload`'s
    /// layout. Nil without JPEG frames, or when some of them are only part of a frame (delta frames).
    var jpegPayload: Data? {
        guard let jpegs = jpegFrames, jpegs.count == count, count > 0 else { return nil }
        if let rects = jpegRects, !rects.allSatisfy({ $0.isWhole(side) }) { return nil }
        var out = Data(capacity: count * 6 + jpegs.reduce(0) { $0 + $1.count })
        for d in delaysMs {
            withUnsafeBytes(of: d.littleEndian) { out.append(contentsOf: $0) }
        }
        for j in jpegs {
            withUnsafeBytes(of: UInt32(j.count).littleEndian) { out.append(contentsOf: $0) }
        }
        for j in jpegs { out.append(j) }
        return out
    }

    /// The 1.28 delta transfer (format 0x03, boards that said `CAPS:animdelta`): every delay (u16 LE), then
    /// per frame x, y, w, h (u8) and its JPEG's length (u32 LE), then the JPEGs (empty for an unchanged
    /// frame). The board patches each frame's rectangle over the frame before. Nil without JPEG frames.
    var deltaPayload: Data? {
        guard let jpegs = jpegFrames, jpegs.count == count, count > 0 else { return nil }
        let rects = jpegRects ?? Array(repeating: .whole(side), count: count)
        guard rects.count == count, rects[0].isWhole(side) else { return nil }
        var out = Data(capacity: count * 10 + jpegs.reduce(0) { $0 + $1.count })
        for d in delaysMs {
            withUnsafeBytes(of: d.littleEndian) { out.append(contentsOf: $0) }
        }
        for (r, j) in zip(rects, jpegs) {
            out.append(contentsOf: [r.x, r.y, r.w, r.h])
            withUnsafeBytes(of: UInt32(j.count).littleEndian) { out.append(contentsOf: $0) }
        }
        for j in jpegs { out.append(j) }
        return out
    }

    /// The JPEGs and rectangles back out of a saved `deltaPayload`. Nil when it doesn't fit `count`.
    static func deltaFrames(fromPayload p: Data, count: Int) -> (jpegs: [Data], rects: [DeltaRect])? {
        let b = [UInt8](p)
        let table = count * 10
        guard count > 0, b.count >= table else { return nil }
        var jpegs: [Data] = []
        var rects: [DeltaRect] = []
        var at = table
        for i in 0..<count {
            let o = count * 2 + i * 8
            let r = DeltaRect(x: b[o], y: b[o + 1], w: b[o + 2], h: b[o + 3])
            let len = Int(b[o + 4]) | Int(b[o + 5]) << 8 | Int(b[o + 6]) << 16 | Int(b[o + 7]) << 24
            guard (r.w == 0) == (len == 0), at + len <= b.count else { return nil }
            jpegs.append(Data(b[at..<(at + len)]))
            rects.append(r)
            at += len
        }
        // Frame 0 is whole: 120 x 120 (before 1.31) or 240 x 240.
        guard at == b.count, let f = rects.first, f.x == 0, f.y == 0, f.w == f.h, f.w == 120 || f.w == 240 else {
            return nil
        }
        return (jpegs, rects)
    }

    /// The JPEG frames back out of a saved `jpegPayload`. Nil when it doesn't fit `count`.
    static func jpegFrames(fromPayload p: Data, count: Int) -> [Data]? {
        let b = [UInt8](p)
        let table = count * 6
        guard count > 0, b.count > table else { return nil }
        var frames: [Data] = []
        var at = table
        for i in 0..<count {
            let o = count * 2 + i * 4
            let len = Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
            guard len > 0, at + len <= b.count else { return nil }
            frames.append(Data(b[at..<(at + len)]))
            at += len
        }
        return at == b.count ? frames : nil
    }

    /// What the board inflates into: every delay (u16 LE), then every frame.
    var rawPayload: Data {
        var out = Data(capacity: count * 2 + count * side * side * 2)
        for d in delaysMs {
            withUnsafeBytes(of: d.littleEndian) { out.append(contentsOf: $0) }
        }
        for f in frames { out.append(f) }
        return out
    }

    /// The first frame at 240 x 240 (a 120 px one pixel-doubled), exactly as the board draws it (the app's
    /// mirror of the board's transition starts from it).
    var firstFrame240: Data {
        let s = side
        if s == 240, let first = frames.first { return first }
        let full = 240
        guard let first = frames.first, first.count == s * s * 2 else { return Data() }
        let scale = full / s
        let src = [UInt8](first)
        var out = [UInt8](repeating: 0, count: full * full * 2)
        for y in 0..<full {
            let sy = (y / scale) * s
            for x in 0..<full {
                let si = (sy + x / scale) * 2
                let di = (y * full + x) * 2
                out[di] = src[si]
                out[di + 1] = src[si + 1]
            }
        }
        return Data(out)
    }

    /// The animation exactly as the keychain plays it (its RGB565 frames), for the app's cover.
    /// `UIImage` animations have one frame length, so each frame is repeated to keep the GIF's own timing.
    /// Call off the main thread.
    func previewImage() -> UIImage? {
        let s = side
        var images: [UIImage] = []
        for f in frames {
            guard let cg = Self.cgImage(rgb565: f, side: s) else { return nil }
            images.append(UIImage(cgImage: cg))
        }
        let plan = Self.repeatPlan(delaysMs: delaysMs.map { Int($0) })
        var sequence: [UIImage] = []
        for (image, n) in zip(images, plan.repeats) {
            sequence.append(contentsOf: repeatElement(image, count: n))
        }
        guard !sequence.isEmpty else { return nil }
        return UIImage.animatedImage(with: sequence, duration: Double(sequence.count * plan.unitMs) / 1000)
    }

    /// One frame length (`unitMs`) and how many times each frame repeats, so frame i lasts about
    /// `delaysMs[i]`. At most ~`maxSlots` slots in all (a longer GIF gets a coarser unit).
    static func repeatPlan(delaysMs: [Int], maxSlots: Int = 240) -> (unitMs: Int, repeats: [Int]) {
        let delays = delaysMs.map { max(minDelayMs, $0) }
        guard let shortest = delays.min() else { return (100, []) }
        let total = delays.reduce(0, +)
        let unit = max(shortest, Int((Double(total) / Double(maxSlots)).rounded(.up)), 1)
        return (unit, delays.map { max(1, Int((Double($0) / Double(unit)).rounded())) })
    }

    private static func cgImage(rgb565 data: Data, side: Int) -> CGImage? {
        guard data.count == side * side * 2 else { return nil }
        let src = [UInt8](data)
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        for i in 0..<(side * side) {
            let v = Int(src[i * 2]) | Int(src[i * 2 + 1]) << 8
            let r = (v >> 11) & 0x1F, g = (v >> 5) & 0x3F, b = v & 0x1F
            rgba[i * 4] = UInt8((r * 255 + 15) / 31)
            rgba[i * 4 + 1] = UInt8((g * 255 + 31) / 63)
            rgba[i * 4 + 2] = UInt8((b * 255 + 15) / 31)
        }
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

extension KeychainAnimation {
    /// Rebuilds a saved animation from its `rawPayload` (delays, then frames) and poster.
    init?(raw: Data, count: Int, posterJPEG: Data) {
        guard count > 0 else { return nil }
        let frameBytes = (raw.count - count * 2) / count
        guard frameBytes == 120 * 120 * 2 || frameBytes == 240 * 240 * 2 else { return nil }
        let bytes = [UInt8](raw)
        guard bytes.count == count * 2 + count * frameBytes else { return nil }
        let delays = (0..<count).map { UInt16(bytes[$0 * 2]) | UInt16(bytes[$0 * 2 + 1]) << 8 }
        let frames = (0..<count).map { k -> Data in
            let start = count * 2 + k * frameBytes
            return Data(bytes[start..<(start + frameBytes)])
        }
        self.init(frames: frames, delaysMs: delays, posterJPEG: posterJPEG)
    }

    /// Rebuilds a saved GIF from its `deltaPayload` alone (1.31: 240 px GIFs keep no raw frames on the
    /// phone, ~20 MB for 15 s): each JPEG decoded and Bayer-dithered over the frame before, as the board does.
    init?(deltaPayload p: Data, count: Int, posterJPEG: Data) {
        guard let delta = Self.deltaFrames(fromPayload: p, count: count) else { return nil }
        let b = [UInt8](p)
        let delays = (0..<count).map { UInt16(b[$0 * 2]) | UInt16(b[$0 * 2 + 1]) << 8 }
        let side = Int(delta.rects[0].w)
        var frames: [Data] = []
        var frame = Data(count: side * side * 2)
        for (r, jpeg) in zip(delta.rects, delta.jpegs) {
            if r.w != 0 {
                let w = Int(r.w), h = Int(r.h)
                guard let image = UIImage(data: jpeg)?.cgImage,
                      let rgba = AnimationPrep.rgba(of: image, width: w, height: h) else { return nil }
                AnimationPrep.ditherBayerRect(rgba, width: w, height: h, x: Int(r.x), y: Int(r.y), into: &frame,
                                              side: side)
            }
            frames.append(frame)
        }
        self.init(frames: frames, delaysMs: delays, posterJPEG: posterJPEG, jpegFrames: delta.jpegs,
                  jpegRects: delta.rects)
    }
}

/// Turns GIF bytes or a video clip into a `KeychainAnimation`. Call off the main thread.
/// Frames are stretched to the square, nothing cropped off (owner's choice 2026-11-24, same as photos),
/// and packed with a fixed ordered (Bayer) dither: error diffusion would change every frame (the picture
/// shimmers) and stop the frames compressing, which is most of what makes a GIF quick to send.
enum AnimationPrep {
    /// One source frame and how long it stays up.
    struct SourceFrame {
        let image: CGImage
        let ms: Int
    }

    /// GIF frames' JPEG quality: 0.80 (owner 2026-12-04: "a little lower quality but more fps"; was 0.90).
    /// About a third smaller than 0.90, so a busy 15 s 240 px GIF fits the board's 4.5 MiB (ANIM_MAX_PACKED),
    /// and a little quicker for the board to decode.
    static let gifJPEGQuality: CGFloat = 0.80

    /// 15 fps since 2026-12-04 (was 12; owner chose more fps).
    static let videoFPS = 15.0
    /// Longest video clip (owner's choice 2026-11-24). The trimmer (`GifTrimmerView`) caps the clip at this.
    static let videoMaxSeconds = 15.0

    // MARK: GIF

    static func fromGIF(_ data: Data) -> KeychainAnimation? {
        guard let frames = gifFrames(data) else { return nil }
        return build(frames)
    }

    /// The data is a GIF with more than one frame (a camera-roll GIF, not a still photo).
    static func isAnimatedGIF(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String? else { return false }
        return type == "com.compuserve.gif" && CGImageSourceGetCount(src) > 1
    }

    /// A GIF from the owner's own camera roll (owner, 2026-12-08: "saved gifs from camera roll dont appear on saved
    /// on your box"): like a GIF made from their video it may be kept on the box's card and listed in Saved on
    /// your box. GIPHY GIFs never come this way (they are downloaded, never picked from Photos).
    static func fromOwnGIF(_ data: Data) -> KeychainAnimation? {
        var animation = fromGIF(data)
        animation?.keepOnKeychain = true
        return animation
    }

    /// Decoded frames, sampled down to `maxFrames`. A dropped frame's time goes to the frame kept before
    /// it, so the GIF keeps its length.
    static func gifFrames(_ data: Data, maxFrames: Int = KeychainAnimation.maxFrames) -> [SourceFrame]? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let n = CGImageSourceGetCount(src)
        guard n > 0 else { return nil }
        let delays = (0..<n).map { gifDelayMs(src, $0) }
        let picks = sampleIndices(count: n, max: maxFrames)
        var frames: [SourceFrame] = []
        for (k, i) in picks.enumerated() {
            let end = k + 1 < picks.count ? picks[k + 1] : n
            let ms = delays[i..<end].reduce(0, +)
            guard let image = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            frames.append(SourceFrame(image: image, ms: ms))
        }
        return frames.isEmpty ? nil : frames
    }

    /// `count` indices spread evenly over `0..<count`, at most `max` of them.
    static func sampleIndices(count: Int, max: Int) -> [Int] {
        guard count > max else { return Array(0..<count) }
        return (0..<max).map { $0 * count / max }
    }

    /// A frame's delay. Browsers show 0-10 ms delays as 100 ms, and so does this.
    private static func gifDelayMs(_ src: CGImageSource, _ i: Int) -> Int {
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [String: Any]
        let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        let seconds = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double)
            ?? 0.1
        let ms = Int((seconds * 1000).rounded())
        return ms <= 10 ? 100 : ms
    }

    // MARK: Video

    static func videoDuration(url: URL) async -> Double? {
        guard let d = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let s = CMTimeGetSeconds(d)
        return s.isFinite && s > 0 ? s : nil
    }

    /// Frames a clip of `seconds` becomes: `videoFPS`, fewer for a long clip so it fits `maxFrames`.
    /// The trimmer shows this count before the GIF is made.
    static func videoFrameCount(seconds: Double) -> Int {
        max(1, min(KeychainAnimation.maxFrames, Int(seconds * videoFPS)))
    }

    /// The video from `start` (seconds) for `length` (nil = to the end), at most `videoMaxSeconds`, as evenly
    /// spaced frames: up to `videoFPS`, fewer for a long clip so it fits `maxFrames` (15 fps up to 12.8 s; a
    /// 15 s clip at ~12.8 fps). The app's own trimmer passes the part picked; no range = the start of the video.
    /// `progress` gets 0...1 as frames are read. Nil when cancelled or unreadable.
    static func fromVideo(url: URL,
                          start: Double = 0,
                          length: Double? = nil,
                          progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> KeychainAnimation? {
        guard let duration = await videoDuration(url: url) else { return nil }
        let from = max(0, min(start, duration))
        let seconds = min(length ?? duration, duration - from, videoMaxSeconds)
        guard seconds > 0 else { return nil }
        let count = videoFrameCount(seconds: seconds)
        let step = seconds / Double(count)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let ms = Int((step * 1000).rounded())
        var frames: [SourceFrame] = []
        for k in 0..<count {
            if Task.isCancelled { return nil }
            let time = CMTime(seconds: from + Double(k) * step, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                frames.append(SourceFrame(image: result.image, ms: ms))
            }
            progress(Double(k + 1) / Double(count))
        }
        if Task.isCancelled { return nil }
        var animation = build(frames)
        animation?.keepOnKeychain = true  // the owner's own video: fine to keep on the keychain's card
        return animation
    }

    // MARK: Building

    static func build(_ frames: [SourceFrame]) -> KeychainAnimation? {
        guard let first = frames.first else { return nil }
        let side = KeychainAnimation.newSide
        var packed: [Data] = []
        var jpegs: [Data]? = []
        var rects: [KeychainAnimation.DeltaRect] = []
        // 1.28: the source pixels as last sent, per pixel. A part of the picture is sent again only once it
        // has moved away from these, so slow drift can't pile up past the threshold.
        var sent: [UInt8]? = nil
        var delays: [UInt16] = []
        for f in frames.prefix(KeychainAnimation.maxFrames) {
            delays.append(UInt16(clamping: max(KeychainAnimation.minDelayMs, f.ms)))
            // 1.27/1.28: the frame (or the part of it that changed) goes over the air as a JPEG; what the
            // keychain shows is its decode, Bayer-dithered by the board's code, so build exactly that here
            // for the app's cover.
            if jpegs != nil, let src = squareRGBA(f.image, side: side) {
                let rect: KeychainAnimation.DeltaRect
                if let prev = sent, !packed.isEmpty {
                    rect = changedRect(src, prev, side: side)
                } else {
                    rect = .whole(side)
                }
                if rect == .unchanged, let last = packed.last {
                    packed.append(last)
                    jpegs?.append(Data())
                    rects.append(rect)
                    continue
                }
                let w = Int(rect.w), h = Int(rect.h), x0 = Int(rect.x), y0 = Int(rect.y)
                let crop = rect.isWhole(side) ? src : cropRGBA(src, side: side, x: x0, y: y0, w: w, h: h)
                if let made = jpegPatch(crop, width: w, height: h) {
                    var frame = rect.isWhole(side) ? Data(count: side * side * 2) : (packed.last ?? Data(count: side * side * 2))
                    ditherBayerRect(made.rgba, width: w, height: h, x: x0, y: y0, into: &frame, side: side)
                    packed.append(frame)
                    jpegs?.append(made.jpeg)
                    rects.append(rect)
                    var ref = sent ?? src
                    for y in y0..<(y0 + h) {
                        let o = (y * side + x0) * 4
                        ref.replaceSubrange(o..<(o + w * 4), with: src[o..<(o + w * 4)])
                    }
                    sent = ref
                    continue
                }
            }
            guard let px = rgb565(f.image, side: side) else { return nil }
            packed.append(px)
            jpegs = nil  // all frames or none
        }
        guard let poster = squareImage(first.image, side: 480),
              let jpeg = UIImage(cgImage: poster).jpegData(compressionQuality: 0.9) else { return nil }
        return KeychainAnimation(frames: packed, delaysMs: delays, posterJPEG: jpeg, jpegFrames: jpegs,
                                 jpegRects: jpegs == nil ? nil : rects)
    }

    /// 1.28: the part of `new` that differs from `old` (both `side` x `side` RGBA), in whole 8 x 8 blocks:
    /// `.unchanged` when no block moved, the whole frame when the changed box covers most of it anyway.
    /// A block counts as changed when its average difference is over ~4 levels or one pixel's over 48, so
    /// video noise and JPEG wobble don't make every frame whole.
    static func changedRect(_ new: [UInt8], _ old: [UInt8], side: Int) -> KeychainAnimation.DeltaRect {
        let blocks = side / 8
        var minX = blocks, minY = blocks, maxX = -1, maxY = -1
        new.withUnsafeBufferPointer { n in
            old.withUnsafeBufferPointer { o in
                for by in 0..<blocks {
                    for bx in 0..<blocks {
                        var sum = 0, peak = 0
                        for y in (by * 8)..<(by * 8 + 8) {
                            var i = (y * side + bx * 8) * 4
                            for _ in 0..<8 {
                                for c in 0..<3 {
                                    let d = abs(Int(n[i + c]) - Int(o[i + c]))
                                    sum += d
                                    if d > peak { peak = d }
                                }
                                i += 4
                            }
                        }
                        if sum > 4 * 192 || peak > 48 {
                            minX = min(minX, bx); maxX = max(maxX, bx)
                            minY = min(minY, by); maxY = max(maxY, by)
                        }
                    }
                }
            }
        }
        guard maxX >= 0 else { return .unchanged }
        let w = (maxX - minX + 1) * 8, h = (maxY - minY + 1) * 8
        if w * h * 10 >= side * side * 7 { return .whole(side) }
        return .init(x: UInt8(minX * 8), y: UInt8(minY * 8), w: UInt8(w), h: UInt8(h))
    }

    /// `w` x `h` RGBA cut out of a `side`-wide RGBA frame at (x, y).
    static func cropRGBA(_ src: [UInt8], side: Int, x: Int, y: Int, w: Int, h: Int) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(w * h * 4)
        for row in y..<(y + h) {
            let o = (row * side + x) * 4
            out.append(contentsOf: src[o..<(o + w * 4)])
        }
        return out
    }

    /// `image` stretched to a `side` square over black, as RGBA bytes.
    static func squareRGBA(_ image: CGImage, side: Int) -> [UInt8]? {
        guard let square = squareImage(image, side: side) else { return nil }
        return rgba(of: square, width: side, height: side)
    }

    static func rgba(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = out.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? out : nil
    }

    /// A `width` x `height` RGBA patch as a JPEG (same quality as covers), and that JPEG decoded again
    /// (what the board will decode).
    static func jpegPatch(_ rgba: [UInt8], width: Int, height: Int) -> (jpeg: Data, rgba: [UInt8])? {
        guard rgba.count == width * height * 4, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: cs,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: gifJPEGQuality),
              let decoded = UIImage(data: jpeg)?.cgImage,
              let back = Self.rgba(of: decoded, width: width, height: height) else { return nil }
        return (jpeg, back)
    }

    /// `image` stretched to a `side` square, as a JPEG (same quality as covers) and as that JPEG decoded
    /// and Bayer-dithered by the shared core (`tx_dither_bayer`), i.e. what the board will show.
    static func jpegFrame(_ image: CGImage, side: Int) -> (jpeg: Data, rgb565: Data)? {
        guard let src = squareRGBA(image, side: side), let made = jpegPatch(src, width: side, height: side) else {
            return nil
        }
        return (made.jpeg, ditherBayerShared(made.rgba, side: side))
    }

    /// `tx_dither_bayer_rect`: a `width` x `height` RGBA patch dithered into place at (x, y) of a `side`-wide
    /// RGB565 frame, with the pattern of the whole frame (the board's delta-frame code).
    static func ditherBayerRect(_ rgba: [UInt8], width: Int, height: Int, x: Int, y: Int, into frame: inout Data,
                                side: Int) {
        precondition(rgba.count == width * height * 4 && frame.count == side * side * 2)
        rgba.withUnsafeBufferPointer { src in
            frame.withUnsafeMutableBytes { dst in
                tx_dither_bayer_rect(src.baseAddress, 4, Int32(width), Int32(height), Int32(x), Int32(y),
                                     dst.bindMemory(to: UInt8.self).baseAddress, Int32(side))
            }
        }
    }

    /// `tx_dither_bayer` over `side` x `side` RGBA: the board's GIF dither (matches `packRGB565Bayer`).
    static func ditherBayerShared(_ rgba: [UInt8], side: Int) -> Data {
        precondition(rgba.count == side * side * 4)
        var out = Data(count: side * side * 2)
        rgba.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBytes { dst in
                tx_dither_bayer(src.baseAddress, 4, Int32(side), Int32(side),
                                dst.bindMemory(to: UInt8.self).baseAddress)
            }
        }
        return out
    }

    /// `image` stretched to a `side` square, over black (transparent GIF pixels).
    static func squareImage(_ image: CGImage, side: Int) -> CGImage? {
        guard image.width > 0, image.height > 0,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(rect)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    /// `image` stretched to a `side` square (over black) as RGB565 little-endian, rounded to the nearest
    /// 565 colour. One draw per frame.
    static func rgb565(_ image: CGImage, side: Int) -> Data? {
        let bytesPerRow = side * 4
        var rgba = [UInt8](repeating: 0, count: side * bytesPerRow)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(rect)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: rect)
            return true
        }
        guard drawn else { return nil }
        return packRGB565Bayer(rgba, side: side)
    }

    /// RGBA bytes -> RGB565 LE with the 8x8 ordered (Bayer) pattern (owner's choice 2026-11-24): smooths
    /// banding like the covers' dither, but the pattern is fixed to the pixel, so it does not crawl from
    /// frame to frame, and it compresses far better than error diffusion. Same thresholds as
    /// `DitherMode.bayer`. Pure black and white stay pure.
    static func packRGB565Bayer(_ rgba: [UInt8], side: Int) -> Data {
        var out = [UInt8](repeating: 0, count: side * side * 2)
        let bayer = ImageProcessor.bayer8
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                let t = (bayer[((y & 7) << 3) | (x & 7)] + 0.5) / 64
                let r = Int(min(255, Float(rgba[i * 4]) + t * 8)) >> 3
                let g = Int(min(255, Float(rgba[i * 4 + 1]) + t * 4)) >> 2
                let b = Int(min(255, Float(rgba[i * 4 + 2]) + t * 8)) >> 3
                let v = UInt16((r << 11) | (g << 5) | b)
                out[i * 2] = UInt8(v & 0xFF)
                out[i * 2 + 1] = UInt8(v >> 8)
            }
        }
        return Data(out)
    }

    /// RGBA bytes -> RGB565 LE (low byte first), rounding each channel.
    static func packRGB565(_ rgba: [UInt8], pixels: Int) -> Data {
        var out = [UInt8](repeating: 0, count: pixels * 2)
        for i in 0..<pixels {
            let r = (Int(rgba[i * 4]) * 31 + 127) / 255
            let g = (Int(rgba[i * 4 + 1]) * 63 + 127) / 255
            let b = (Int(rgba[i * 4 + 2]) * 31 + 127) / 255
            let v = UInt16((r << 11) | (g << 5) | b)
            out[i * 2] = UInt8(v & 0xFF)
            out[i * 2 + 1] = UInt8(v >> 8)
        }
        return Data(out)
    }
}
