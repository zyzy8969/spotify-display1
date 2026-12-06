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

/// The colours, place and dim the words are drawn with, for the board message and the app's copy.
struct SongTextStyle: Equatable {
    /// 0xRRGGBB, plain sRGB 8-bit (screen colours: no gamma).
    var bg: UInt32
    var fg: UInt32
    /// 0...100: how far the art under the band / screen is pulled toward `bg` (100 = solid).
    var dim: Int
    var place: SongTextPlace

    static func automatic(dark: Bool, place: SongTextPlace, dim: Int) -> SongTextStyle {
        SongTextStyle(bg: dark ? 0x000000 : 0xFFFFFF, fg: dark ? 0xFFFFFF : 0x000000, dim: dim, place: place)
    }
}

struct SongTextLayout: Equatable {
    /// Height in board pixels (the layout is always 240 wide; 240 rows = the whole screen).
    let rows: Int
    /// 30 bytes a row, most significant bit = leftmost pixel, 1 = a word pixel.
    let mask: Data
    /// The same words, white on clear, 240 x rows, for the app's copy over its cover.
    let image: UIImage
    /// Whole-screen layout (left-aligned words, centred up and down) rather than a band.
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

    /// `screen`: the whole-screen layout (BLE 1.37), otherwise the band along an edge.
    static func make(title: String, artist: String, screen: Bool = false) -> SongTextLayout? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !artist.isEmpty else { return nil }
        // A comfortable reading size, not the biggest possible: the band grows with the lines, never the letters.
        // (Whole screen: the biggest title that keeps to 3 lines and the block to ~200 px.)
        let top = screen ? screenMaxSize : maxSize
        for size in stride(from: Double(top), through: Double(minSize), by: -1.0) {
            if let l = attempt(title: title, artist: artist, size: CGFloat(size), strict: true, screen: screen) { return l }
        }
        // Still too long at the smallest size: drop whole words from the end of the title.
        var words = title.split(separator: " ").map(String.init)
        while words.count > 1 {
            words.removeLast()
            if let l = attempt(title: words.joined(separator: " ") + "\u{2026}", artist: artist, size: minSize,
                               strict: true, screen: screen) {
                return l
            }
        }
        return attempt(title: title, artist: artist, size: minSize, strict: false, screen: screen)
    }

    private static func fonts(_ size: CGFloat) -> (UIFont, UIFont) {
        (UIFont.systemFont(ofSize: size, weight: .bold), UIFont.systemFont(ofSize: max(13, (size * 0.72).rounded()), weight: .semibold))
    }

    private static func attempt(title: String, artist: String, size: CGFloat, strict: Bool, screen: Bool) -> SongTextLayout? {
        let pad = screen ? screenPad : self.pad
        let maxW = CGFloat(width) - pad * 2
        let (tf, af) = fonts(size)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        // Bands keep the words on the right; the whole screen has them on the left.
        para.alignment = screen ? .left : .right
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
