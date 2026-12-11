import SwiftUI
import UIKit

/// The song's title and artist over the cover, on the box and on the app's cover (BLE_PROTOCOL 1.36, owner
/// 2026-12-06). The app lays the words out here and sends the board a 1-bit mask; the board only paints it.
/// Owner's pick (2026-12-06, Figma section 11): a band along the bottom, the words right-aligned, as tall as it
/// needs to show the whole title and artist legibly (up to half the cover). Lines break between words only.
///
/// BLE 1.37 (owner, 2026-12-06): "text left-aligned, centred, fades in, words arrive with the cover not after;
/// cached covers keep only the artwork". So there is also a whole-screen layout (words on the left, centred up
/// and down, the art dimmed under them), the colours can be the owner's own, the board fades the words in, and
/// the app sends them ahead with HOLD so they appear together with the cover. The words are never baked into
/// a cover: the SD cache keeps only the artwork.
///
/// Owner, 2026-12-06 (later): fade in and out slower (Slow / Normal / Fast), the words aligned Left / Middle /
/// Right / Justified (poster style: every line sized to the same width), and a colour taken from the album
/// cover. The layout is all app-side: the board still only gets a mask, colours and a fade time.
enum SongTextLook: String, CaseIterable {
    /// A plain band in the board's theme: black with white words (night), white with black words (day).
    case band
    /// No band: white words with a black edge straight on the art.
    case onArt
}

enum SongTextPlace: String, CaseIterable {
    /// `screen` needs BLE 1.37 (`CAPS:songtext2`); older boards only know the two bands.
    case bottom, top, screen
}

/// When the title and artist show by themselves (Settings > Song details; owner, 2026-12-08).
enum SongTextWhen: String, CaseIterable {
    case start, end, both

    var title: String {
        switch self {
        case .start: return "Start"
        case .end: return "End"
        case .both: return "Both"
        }
    }
}

/// Timed words (BLE 1.38): the box shows them `delayMs` after the cover (`start`) and / or in `endInMs`
/// (nil = not at the end), each time for `holdMs`.
struct SongTextTiming {
    var start: Bool
    var delayMs: Int
    var holdMs: Int
    var endInMs: Int?
}

/// How the words sit in the band / on the screen. `auto` (nothing picked yet) is right for a band, left for the
/// whole screen, as the owner picked earlier.
enum SongTextAlign: String, CaseIterable {
    case auto, left, middle, right, justified

    func resolved(screen: Bool) -> SongTextAlign {
        self == .auto ? (screen ? .left : .right) : self
    }
}

/// The typeface of the words (key `songTextFont`, owner 2026-12-11: "we should be able to choose what font for
/// song details"). Only fonts every iPhone has. The words reach the box as a drawn mask, so this is app-side only:
/// nothing about it goes over the air and any board shows it.
enum SongTextFont: String, CaseIterable {
    case standard, rounded, serif, mono, narrow, chalk, marker, typewriter

    var title: String {
        switch self {
        case .standard: return "Default"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .mono: return "Mono"
        case .narrow: return "Narrow"
        case .chalk: return "Chalk"
        case .marker: return "Marker"
        case .typewriter: return "Typewriter"
        }
    }

    /// `bold`: the title's weight; otherwise the artist's (semibold where the family has it).
    func font(_ size: CGFloat, bold: Bool) -> UIFont {
        let weight: UIFont.Weight = bold ? .bold : .semibold
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        func design(_ d: UIFontDescriptor.SystemDesign) -> UIFont {
            system.fontDescriptor.withDesign(d).map { UIFont(descriptor: $0, size: size) } ?? system
        }
        /// A named face: `heavy` for the title, `light` for the artist (the same name when the family has one weight).
        func named(_ heavy: String, _ light: String) -> UIFont {
            UIFont(name: bold ? heavy : light, size: size) ?? system
        }
        switch self {
        case .standard: return system
        case .rounded: return design(.rounded)
        case .serif: return design(.serif)
        case .mono: return design(.monospaced)
        case .narrow: return UIFont.systemFont(ofSize: size, weight: weight, width: .condensed)
        case .chalk: return named("ChalkboardSE-Bold", "ChalkboardSE-Regular")
        case .marker: return named("MarkerFelt-Wide", "MarkerFelt-Wide")
        case .typewriter: return named("AmericanTypewriter-Bold", "AmericanTypewriter-Semibold")
        }
    }
}

/// Where the words' colours come from. Stored under `songTextColors` ("custom" and "auto" were the first two).
enum SongTextColourMode: String, CaseIterable {
    case auto, cover, custom
}

/// How long the words fade in and out (owner: "fade in and out slower"). Sent as `fadeMs` in the 1.37 header and
/// used for the app's copy too.
enum SongTextFade: Int, CaseIterable {
    case slow = 1500, normal = 1000, fast = 500

    var title: String {
        switch self {
        case .slow: return "Slow"
        case .normal: return "Normal"
        case .fast: return "Fast"
        }
    }
}

/// A background / text colour pair taken from a cover.
struct SongTextCoverColours: Equatable {
    let bg: UInt32
    let fg: UInt32
}

/// The colours, place and dim the words are drawn with, for the board message and the app's copy.
struct SongTextStyle: Equatable {
    /// 0xRRGGBB, plain sRGB 8-bit (screen colours: no gamma).
    var bg: UInt32
    var fg: UInt32
    /// 0...100: how far the art under the band / screen is pulled toward `bg` (100 = solid).
    var dim: Int
    var place: SongTextPlace
    /// Fade in / out, in milliseconds.
    var fadeMs: Int = SongTextFade.normal.rawValue

    static func automatic(dark: Bool, place: SongTextPlace, dim: Int, fadeMs: Int = SongTextFade.normal.rawValue) -> SongTextStyle {
        SongTextStyle(bg: dark ? 0x000000 : 0xFFFFFF, fg: dark ? 0xFFFFFF : 0x000000, dim: dim, place: place, fadeMs: fadeMs)
    }
}

/// A colour for the words' background taken from the cover, with a text colour that reads on it (contrast of at
/// least 4.5 : 1): dark covers give a darkened background with white words, light ones a light background with
/// black words.
enum SongTextCoverColour {
    static func colours(from image: UIImage) -> SongTextCoverColours? {
        guard let cg = image.cgImage else { return nil }
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                      bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        // Average, with the more colourful pixels counting for more (a grey sky should not wash out a red cover).
        var sr = 0.0, sg = 0.0, sb = 0.0, sw = 0.0
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            let w = 0.25 + (mx - mn)
            sr += r * w; sg += g * w; sb += b * w; sw += w
        }
        guard sw > 0 else { return nil }
        var r = sr / sw, g = sg / sw, b = sb / sw
        let l = luminance(r, g, b)
        let fg: UInt32
        if l < 0.4 {
            // White words: darken until the contrast is at least 4.5.
            var k = 1.0
            while k > 0.04 && contrast(1.0, luminance(r * k, g * k, b * k)) < 4.5 { k -= 0.04 }
            r *= k; g *= k; b *= k
            fg = 0xFFFFFF
        } else {
            // Black words: lighten toward white until the contrast is at least 4.5 (a light cover already is).
            var t = 0.0
            while t < 1.0 && contrast(luminance(r + (1 - r) * t, g + (1 - g) * t, b + (1 - b) * t), 0.0) < 4.5 { t += 0.04 }
            r += (1 - r) * t; g += (1 - g) * t; b += (1 - b) * t
            fg = 0x000000
        }
        func byte(_ v: Double) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        return SongTextCoverColours(bg: (byte(r) << 16) | (byte(g) << 8) | byte(b), fg: fg)
    }

    private static func lin(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * lin(max(0, min(1, r))) + 0.7152 * lin(max(0, min(1, g))) + 0.0722 * lin(max(0, min(1, b)))
    }

    private static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

struct SongTextLayout: Equatable {
    /// Height in board pixels (the layout is always 240 wide; 240 rows = the whole screen).
    let rows: Int
    /// 30 bytes a row, most significant bit = leftmost pixel, 1 = a word pixel.
    let mask: Data
    /// The same words, white on clear, 240 x rows, for the app's copy over its cover.
    let image: UIImage
    /// Whole-screen layout (centred up and down) rather than a band.
    let screen: Bool

    static func == (a: SongTextLayout, b: SongTextLayout) -> Bool { a.mask == b.mask && a.rows == b.rows && a.screen == b.screen }
}

enum SongTextRenderer {
    static let width = 240
    /// At most half the cover (the board's limit is 120 rows) for a band.
    static let maxRows = 120
    /// Never smaller than this, so it stays legible on the 1.3" screen.
    static let minSize: CGFloat = 15
    /// The title's size when it fits; smaller only for long titles.
    static let maxSize: CGFloat = 24
    /// Whole screen: the title may grow to this, in at most 3 lines, the block within 200 of the 240 rows.
    static let screenMaxSize: CGFloat = 40
    private static let screenMaxTitleLines = 3
    private static let screenMaxBlock: CGFloat = 200
    private static let pad: CGFloat = 10
    private static let screenPad: CGFloat = 14

    /// `screen`: the whole-screen layout (BLE 1.37), otherwise the band along an edge. `align` as picked
    /// (`.auto` = right for a band, left for the whole screen).
    static func make(title: String, artist: String, screen: Bool = false, align: SongTextAlign = .auto,
                     font: SongTextFont = .standard) -> SongTextLayout? {
        face = font
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !artist.isEmpty else { return nil }
        let how = align.resolved(screen: screen)
        if how == .justified {
            return justified(title: title, artist: artist, screen: screen)
        }
        // A comfortable reading size, not the biggest possible: the band grows with the lines, never the letters.
        // (Whole screen: the biggest title that keeps to 3 lines and the block to ~200 px.)
        let top = screen ? screenMaxSize : maxSize
        for size in stride(from: Double(top), through: Double(minSize), by: -1.0) {
            if let l = attempt(title: title, artist: artist, size: CGFloat(size), strict: true, screen: screen, align: how) { return l }
        }
        // Still too long at the smallest size: drop whole words from the end of the title.
        var words = title.split(separator: " ").map(String.init)
        while words.count > 1 {
            words.removeLast()
            if let l = attempt(title: words.joined(separator: " ") + "\u{2026}", artist: artist, size: minSize,
                               strict: true, screen: screen, align: how) {
                return l
            }
        }
        return attempt(title: title, artist: artist, size: minSize, strict: false, screen: screen, align: how)
    }

    /// The typeface of the layout being made (set by `make`; layouts are made on the main thread only).
    private static var face: SongTextFont = .standard

    private static func fonts(_ size: CGFloat) -> (UIFont, UIFont) {
        (face.font(size, bold: true), face.font(max(13, (size * 0.72).rounded()), bold: false))
    }

    private static func attempt(title: String, artist: String, size: CGFloat, strict: Bool, screen: Bool,
                                align: SongTextAlign) -> SongTextLayout? {
        let pad = screen ? screenPad : self.pad
        let maxW = CGFloat(width) - pad * 2
        let (tf, af) = fonts(size)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        switch align {
        case .left: para.alignment = .left
        case .middle: para.alignment = .center
        default: para.alignment = .right
        }
        let tAttr: [NSAttributedString.Key: Any] = [.font: tf, .foregroundColor: UIColor.white, .paragraphStyle: para]
        let aAttr: [NSAttributedString.Key: Any] = [.font: af, .foregroundColor: UIColor.white, .paragraphStyle: para]
        // Whole words only: every word must fit on a line by itself.
        if strict {
            if !wordsFit(title, tAttr, maxW) || !wordsFit(artist, aAttr, maxW) { return nil }
        }
        let box = CGSize(width: maxW, height: .greatestFiniteMagnitude)
        let tH: CGFloat = title.isEmpty ? 0
            : ceil((title as NSString).boundingRect(with: box, options: .usesLineFragmentOrigin, attributes: tAttr, context: nil).height)
        let aH: CGFloat = artist.isEmpty ? 0
            : ceil((artist as NSString).boundingRect(with: box, options: .usesLineFragmentOrigin, attributes: aAttr, context: nil).height)
        let gap: CGFloat = (tH > 0 && aH > 0) ? 2 : 0

        let h: Int
        var startY: CGFloat
        if screen {
            let block = tH + gap + aH
            let titleLines = tH > 0 ? Int((tH / max(1, tf.lineHeight)).rounded()) : 0
            if strict && (titleLines > screenMaxTitleLines || block > screenMaxBlock) { return nil }
            h = 240
            startY = max(0, ((CGFloat(h) - block) / 2).rounded())
        } else {
            let total: CGFloat = pad * 1.6 + tH + gap + aH
            let rows = Int(ceil(total))
            if strict && rows > maxRows { return nil }
            h = min(rows, 120)
            startY = pad * 0.8
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: h), format: format).image { _ in
            var y = startY
            if tH > 0 {
                (title as NSString).draw(with: CGRect(x: pad, y: y, width: maxW, height: tH),
                                         options: .usesLineFragmentOrigin, attributes: tAttr, context: nil)
                y += tH + gap
            }
            if aH > 0 {
                (artist as NSString).draw(with: CGRect(x: pad, y: y, width: maxW, height: aH),
                                          options: .usesLineFragmentOrigin, attributes: aAttr, context: nil)
            }
        }
        guard let mask = bits(of: image, rows: h) else { return nil }
        return SongTextLayout(rows: h, mask: mask, image: image, screen: screen)
    }

    // MARK: Justified (poster style)

    private struct PosterLine {
        let text: String
        let bold: Bool
        /// The font size at which the line spans the whole width (before any shrink).
        var size: CGFloat
    }

    /// Every line is sized so all of them span the same width. Line breaks fall between words only; the title
    /// takes up to 3 lines (more only if it would be tiny otherwise), the artist up to 2. If the block would be
    /// taller than the room, every line shrinks by the same factor (and the block is centred sideways).
    private static func justified(title: String, artist: String, screen: Bool) -> SongTextLayout? {
        let pad = screen ? screenPad : self.pad
        let maxW = CGFloat(width) - pad * 2
        let availH: CGFloat = screen ? screenMaxBlock : CGFloat(maxRows) - pad * 1.6
        let tWords = title.split(separator: " ").map(String.init)
        let aWords = artist.split(separator: " ").map(String.init)
        let titleCap: CGFloat = 64
        let artistCap: CGFloat = 34
        let gap: CGFloat = (tWords.isEmpty || aWords.isEmpty) ? 0 : 4

        var best: [PosterLine]?
        var bestScore: CGFloat = -1
        var bestScale: CGFloat = 1
        for pass in 0..<2 {
            let maxT = pass == 0 ? 3 : 5
            let maxA = pass == 0 ? 2 : 3
            let tOpts = splits(tWords, maxLines: maxT, bold: true, maxW: maxW, cap: titleCap)
            let aOpts = splits(aWords, maxLines: maxA, bold: false, maxW: maxW, cap: artistCap)
            for t in tOpts {
                for a in aOpts {
                    let lines = t + a
                    if lines.isEmpty { continue }
                    var h: CGFloat = 0
                    for l in lines {
                        let f = face.font(l.size, bold: l.bold)
                        h += f.lineHeight
                    }
                    h += gap
                    let scale = min(1, availH / max(1, h))
                    let smallest = (lines.map { $0.size }.min() ?? 1) * scale
                    // Biggest smallest-line wins; fewer lines on a tie (the options come fewest first).
                    if smallest > bestScore + 0.01 {
                        bestScore = smallest
                        best = lines
                        bestScale = scale
                    }
                }
            }
            if bestScore >= 11 { break }
        }
        guard let lines = best else { return nil }

        // Final sizes and the block's height.
        var sized: [(PosterLine, CGFloat, UIFont)] = []
        var total: CGFloat = 0
        var firstArtist = true
        for l in lines {
            let size = max(6, l.size * bestScale)
            let f = face.font(size, bold: l.bold)
            if !l.bold && firstArtist { total += gap; firstArtist = false }
            sized.append((l, size, f))
            total += f.lineHeight
        }
        total = ceil(total)
        let h: Int
        var startY: CGFloat
        if screen {
            h = 240
            startY = max(0, ((CGFloat(h) - total) / 2).rounded())
        } else {
            h = min(Int(ceil(pad * 1.6 + total)), maxRows)
            startY = pad * 0.8
        }

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byClipping
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: h), format: format).image { _ in
            var y = startY
            var artistStarted = false
            for (l, _, f) in sized {
                if !l.bold && !artistStarted { y += gap; artistStarted = true }
                let attr: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white, .paragraphStyle: para]
                (l.text as NSString).draw(in: CGRect(x: pad, y: y, width: maxW, height: f.lineHeight), withAttributes: attr)
                y += f.lineHeight
            }
        }
        guard let mask = bits(of: image, rows: h) else { return nil }
        return SongTextLayout(rows: h, mask: mask, image: image, screen: screen)
    }

    /// For 1...maxLines lines (fewest first): the split of the words into that many runs whose natural widths are
    /// as even as possible (smallest widest line), each line with the font size that spans `maxW`.
    private static func splits(_ words: [String], maxLines: Int, bold: Bool, maxW: CGFloat, cap: CGFloat) -> [[PosterLine]] {
        let m = words.count
        guard m > 0 else { return [[]] }
        let ref: CGFloat = 20
        let font = face.font(ref, bold: bold)
        // w[j][i]: natural width of words j..<i at the reference size.
        var w = [[CGFloat]](repeating: [CGFloat](repeating: 0, count: m + 1), count: m + 1)
        for j in 0..<m {
            for i in (j + 1)...m {
                w[j][i] = (words[j..<i].joined(separator: " ") as NSString).size(withAttributes: [.font: font]).width
            }
        }
        var out: [[PosterLine]] = []
        for n in 1...min(maxLines, m) {
            // best[k][i]: smallest widest line splitting the first i words into k lines.
            let inf = CGFloat.greatestFiniteMagnitude
            var best = [[CGFloat]](repeating: [CGFloat](repeating: inf, count: m + 1), count: n + 1)
            var cut = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
            best[0][0] = 0
            for k in 1...n {
                for i in k...m {
                    for j in (k - 1)..<i where best[k - 1][j] < inf {
                        let v = max(best[k - 1][j], w[j][i])
                        if v < best[k][i] { best[k][i] = v; cut[k][i] = j }
                    }
                }
            }
            guard best[n][m] < inf else { continue }
            var ranges: [(Int, Int)] = []
            var i = m
            var k = n
            while k > 0 {
                let j = cut[k][i]
                ranges.insert((j, i), at: 0)
                i = j
                k -= 1
            }
            var lines: [PosterLine] = []
            for (j, i2) in ranges {
                let text = words[j..<i2].joined(separator: " ")
                let size = min(cap, ref * maxW / max(1, w[j][i2]) * 0.99)
                lines.append(PosterLine(text: text, bold: bold, size: size))
            }
            out.append(lines)
        }
        return out.isEmpty ? [[]] : out
    }

    private static func wordsFit(_ text: String, _ attr: [NSAttributedString.Key: Any], _ maxW: CGFloat) -> Bool {
        for w in text.split(separator: " ") {
            let width: CGFloat = (String(w) as NSString).size(withAttributes: attr).width
            if width > maxW { return false }
        }
        return true
    }

    /// The word pixels (alpha over 110 of 255) as 30 bytes a row.
    private static func bits(of image: UIImage, rows: Int) -> Data? {
        guard let cg = image.cgImage else { return nil }
        let w = width
        var alpha = [UInt8](repeating: 0, count: w * rows)
        let ok: Bool = alpha.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: rows))
            return true
        }
        guard ok else { return nil }
        let rowBytes = w / 8
        var out = [UInt8](repeating: 0, count: rowBytes * rows)
        for r in 0..<rows {
            for x in 0..<w where alpha[r * w + x] > 110 {
                out[r * rowBytes + x / 8] |= UInt8(0x80 >> (x % 8))
            }
        }
        return Data(out)
    }
}

/// The app's copy of the words over its cover, drawn from the same layout and colours the board got:
/// the art under the band / screen is pulled toward the background colour by `dim` percent, words in the text colour.
struct SongTextMirror: View {
    let layout: SongTextLayout
    /// Only a pre-1.37 board's "words straight on the art" look (never set from the UI any more).
    let look: SongTextLook
    let style: SongTextStyle
    let side: CGFloat

    var body: some View {
        let h = side * CGFloat(layout.rows) / CGFloat(SongTextRenderer.width)
        ZStack {
            if look == .onArt {
                Rectangle().fill(Color.black.opacity(0.25))
                Image(uiImage: layout.image).resizable().interpolation(.high)
                    .shadow(color: .black, radius: 0, x: 1, y: 1)
                    .shadow(color: .black, radius: 1.5)
            } else {
                Rectangle().fill(Color(hex: style.bg).opacity(Double(max(0, min(100, style.dim))) / 100))
                Image(uiImage: layout.image).resizable().interpolation(.high)
                    .renderingMode(.template)
                    .foregroundStyle(Color(hex: style.fg))
            }
        }
        .frame(width: side, height: h)
        .frame(width: side, height: side, alignment: style.place == .top ? .top : .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
