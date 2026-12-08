import SwiftUI
import UIKit
import PhotosUI

// Text on the box (owner, 2026-12-04: "write any message ... we need a max character limit so its legible").
// The message is drawn here as a 240x240 picture and sent like a photo: no BLE change.

/// A message shown before, kept so it can be sent again.
struct TextMessageEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    /// Background colour (RGB hex).
    var paper: UInt32
    var created = Date()
    /// nil = the app's font.
    var font: TextFace? = nil
    /// Words colour; nil = black or white, whichever reads better on `paper`.
    var ink: UInt32? = nil
    /// Letter size in panel pixels; nil = the biggest that fits.
    var size: Double? = nil
    /// Where the words sit, moved from the centre by this many panel pixels (owner, 2026-12-06: "you should be
    /// able to move the words"). nil = centred; optional so older saved messages still load.
    var dx: Double? = nil
    var dy: Double? = nil
    /// Turned by this many degrees, clockwise (owner, 2026-12-08); nil = upright.
    var rot: Double? = nil
    /// A photo behind the words (file name in `TextBackgrounds`); nil = the plain `paper` colour.
    var photo: String? = nil

    var offset: CGSize { CGSize(width: dx ?? 0, height: dy ?? 0) }
    var angle: Double { rot ?? 0 }

    var face: TextFace { font ?? .app }
}

/// Fonts for a message (owner, 2026-12-04: "times new roman, serif, arial, helvetica the basics, comic sans,
/// and the apps font ... impact the meme font"). iOS ships all of these except Comic Sans and Impact, which
/// are Microsoft's and may not be bundled. Comic and Meme use the open (OFL) lookalikes Comic Neue and
/// Anton (bundled in Resources/Fonts with their licences since 2026-12-04; Chalkboard SE and Futura
/// Condensed ExtraBold if a file goes missing).
enum TextFace: String, Codable, CaseIterable, Identifiable {
    case app, helvetica, arial, times, serif, comic, meme
    var id: String { rawValue }

    var name: String {
        switch self {
        case .app: return "the box"
        case .helvetica: return "Helvetica"
        case .arial: return "Arial"
        case .times: return "Times"
        case .serif: return "Serif"
        case .comic: return "Comic"
        case .meme: return "Meme"
        }
    }

    /// PostScript names tried in order; the first one installed wins.
    private var postScript: [String] {
        switch self {
        case .app: return []
        case .helvetica: return ["Helvetica-Bold"]
        case .arial: return ["Arial-BoldMT"]
        case .times: return ["TimesNewRomanPS-BoldMT"]
        case .serif: return ["Georgia-Bold"]
        case .comic: return ["ComicNeue-Bold", "ChalkboardSE-Bold"]
        case .meme: return ["Anton-Regular", "Futura-CondensedExtraBold"]
        }
    }

    /// Meme text: capitals with an outline, so it reads on any background.
    var isMeme: Bool { self == .meme }

    func uiFont(_ size: CGFloat) -> UIFont {
        for name in postScript { if let f = UIFont(name: name, size: size) { return f } }
        if self == .app {
            let descriptor = UIFontDescriptor(fontAttributes: [
                .family: BrandFonts.display,
                .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold],
            ])
            let f = UIFont(descriptor: descriptor, size: size)
            if f.familyName == BrandFonts.display { return f }
        }
        return .systemFont(ofSize: size, weight: .bold)
    }
}

@MainActor
final class TextMessageStore: ObservableObject {
    static let shared = TextMessageStore()
    static let maxKept = 30

    @Published private(set) var entries: [TextMessageEntry] = []

    private let url: URL? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("TextMessages.v1.json")

    private init() {
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([TextMessageEntry].self, from: data) {
            entries = saved
        }
    }

    /// Newest first; the same message again moves to the top instead of being listed twice.
    func add(text: String, paper: UInt32, face: TextFace, ink: UInt32?, size: Double?, offset: CGSize = .zero,
             angle: Double = 0, photo: String? = nil) {
        let rot: Double? = angle == 0 ? nil : angle
        let dx: Double? = offset.width == 0 ? nil : Double(offset.width)
        let dy: Double? = offset.height == 0 ? nil : Double(offset.height)
        entries.removeAll { $0.text == text && $0.paper == paper && $0.face == face && $0.ink == ink && $0.size == size
            && $0.dx == dx && $0.dy == dy && $0.rot == rot && $0.photo == photo }
        entries.insert(TextMessageEntry(text: text, paper: paper, font: face, ink: ink, size: size, dx: dx, dy: dy, rot: rot,
                                        photo: photo), at: 0)
        if entries.count > Self.maxKept { entries.removeLast(entries.count - Self.maxKept) }
        save()
    }

    func remove(_ entry: TextMessageEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }
}

/// Draws a message for the 240x240 panel: the biggest size that fits, never below `minPoint`.
enum TextRenderer {
    /// 80 characters on at most 6 lines fit at `minPoint` or larger (about 14 characters a line).
    static let maxCharacters = 80
    static let maxLines = 6
    /// Smallest letters on the 240 px panel; below this the 1.3" screen gets hard to read.
    static let minPoint: CGFloat = 26
    static let maxPoint: CGFloat = 200
    static let side: CGFloat = 240
    static let inset: CGFloat = 16

    static let palette: [UInt32] = [0x000000, 0xFFFFFF, 0x0A84FF, 0x34C759, 0xFF3B30, 0xFF9F0A, 0xFF375F, 0xBF5AF2]

    /// Keeps a typed message inside the limits (characters, then lines).
    static func clamp(_ text: String) -> String {
        var s = String(text.prefix(maxCharacters))
        let lines = s.components(separatedBy: "\n")
        if lines.count > maxLines { s = lines.prefix(maxLines).joined(separator: "\n") }
        return s
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Black words on light colours, white on dark ones.
    static func autoInk(on paper: UInt32) -> UInt32 {
        func lin(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let l = 0.2126 * lin(paper >> 16 & 0xFF) + 0.7152 * lin(paper >> 8 & 0xFF) + 0.0722 * lin(paper & 0xFF)
        return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? 0x000000 : 0xFFFFFF
    }

    /// Words colour: the chosen one, else automatic (meme text is white, outlined in black).
    static func resolvedInk(_ ink: UInt32?, paper: UInt32, face: TextFace) -> UInt32 {
        ink ?? (face.isMeme ? 0xFFFFFF : autoInk(on: paper))
    }

    private static func attributed(_ text: String, size: CGFloat, ink: UInt32, face: TextFace) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = face.isMeme ? 0.9 : 0.95
        var attrs: [NSAttributedString.Key: Any] = [
            .font: face.uiFont(size), .foregroundColor: QRRenderer.color(ink), .paragraphStyle: para,
        ]
        if face.isMeme {
            // Negative width = fill and outline; the outline is black or white, opposite the words.
            attrs[.strokeColor] = QRRenderer.color(autoInk(on: ink))
            attrs[.strokeWidth] = -5.0
        }
        return NSAttributedString(string: face.isMeme ? text.uppercased() : text, attributes: attrs)
    }

    /// True when every word fits on one line at this size.
    private static func wordsStayWhole(_ text: String, size: CGFloat, face: TextFace) -> Bool {
        let box = side - inset * 2
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            if ceil(attributed(String(word), size: size, ink: 0, face: face).size().width) > box { return false }
        }
        return true
    }

    /// The largest point size whose text fits the square (binary search, whole points).
    static func fittingSize(_ text: String, face: TextFace) -> CGFloat {
        let box = side - inset * 2
        var lo = minPoint, hi = maxPoint
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded(.down)
            let r = attributed(text, size: mid, ink: 0, face: face)
                .boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            // No word may be broken across lines (owner, 2026-12-08: "4 letters became 3 and 1"): the size
            // must also keep every word whole, unless even the smallest size cannot.
            if r.height <= box && r.width <= box + 0.5 && wordsStayWhole(text, size: mid, face: face) { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The picture the box shows (scale 1 = 240 px), or bigger for a crisp preview.
    /// Letter size actually drawn: the chosen one (never below `minPoint`), made smaller only if the
    /// message would not fit the square at it; nil = the biggest that fits.
    static func pointSize(_ words: String, face: TextFace, size: CGFloat?) -> CGFloat {
        let fit = fittingSize(words, face: face)
        guard let size else { return fit }
        // A chosen size may go past what fits (owner, 2026-12-08: scale up and down freely); the words are
        // then bigger than the square and can be moved around.
        return min(max(minPoint, size), maxPoint)
    }

    /// The offset as it can be drawn: the words may go off the square (owner, 2026-12-08), but a corner of
    /// the turned block always stays on it so they can be dragged back.
    static func clampedOffset(_ text: String, face: TextFace, size: CGFloat?, offset: CGSize,
                              angle: Double = 0) -> CGSize {
        let words = trimmed(text)
        guard !words.isEmpty else { return .zero }
        let r = blockSize(words, face: face, size: size)
        return clamp(offset, width: r.width, height: r.height, angle: angle)
    }

    private static func clamp(_ offset: CGSize, width: CGFloat, height: CGFloat, angle: Double) -> CGSize {
        let a = CGFloat(angle * Double.pi / 180)
        let ex = (abs(width * cos(a)) + abs(height * sin(a))) / 2
        let ey = (abs(width * sin(a)) + abs(height * cos(a))) / 2
        let keep: CGFloat = 24
        let mx = side / 2 + ex - keep, my = side / 2 + ey - keep
        return CGSize(width: min(max(-mx, offset.width), mx), height: min(max(-my, offset.height), my))
    }

    private static func blockSize(_ words: String, face: TextFace, size: CGFloat?) -> CGSize {
        let s = attributed(words, size: pointSize(words, face: face, size: size), ink: 0, face: face)
        let r = s.boundingRect(with: CGSize(width: side - inset * 2, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: min(side - inset * 2, ceil(r.width)), height: r.height)
    }

    static func image(_ text: String, paper: UInt32, ink: UInt32? = nil, face: TextFace = .app,
                      size: CGFloat? = nil, offset: CGSize = .zero, angle: Double = 0, photo: UIImage? = nil,
                      scale: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            QRRenderer.color(paper).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            // A photo behind the words: filled to the square (owner, 2026-12-06).
            var under = paper
            if let photo {
                let k = max(side / photo.size.width, side / photo.size.height)
                let w = photo.size.width * k, h = photo.size.height * k
                photo.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
                under = TextBackgrounds.average(photo)
            }
            let words = trimmed(text)
            guard !words.isEmpty else { return }
            if photo != nil && !face.isMeme {
                // A soft edge in the opposite colour so the words read on any part of the photo.
                let edge = resolvedInk(ink, paper: under, face: face) == 0xFFFFFF ? UIColor.black : UIColor.white
                ctx.cgContext.setShadow(offset: .zero, blur: 4, color: edge.withAlphaComponent(0.9).cgColor)
            }
            let s = attributed(words, size: pointSize(words, face: face, size: size),
                               ink: resolvedInk(ink, paper: under, face: face), face: face)
            let box = side - inset * 2
            let r = s.boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            // Centred lines in a box as wide as the widest line, placed where the person moved it.
            let w = min(box, ceil(r.width))
            let o = clamp(offset, width: w, height: r.height, angle: angle)
            ctx.cgContext.translateBy(x: side / 2 + o.width, y: side / 2 + o.height)
            ctx.cgContext.rotate(by: CGFloat(angle * Double.pi / 180))
            s.draw(with: CGRect(x: -w / 2, y: -r.height / 2, width: w, height: r.height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }

    static func boxJPEG(_ text: String, paper: UInt32, ink: UInt32?, face: TextFace, size: CGFloat?,
                        offset: CGSize = .zero, angle: Double = 0, photo: UIImage? = nil) -> Data? {
        image(text, paper: paper, ink: ink, face: face, size: size, offset: offset, angle: angle, photo: photo)
            .jpegData(compressionQuality: 0.95)
    }

    static func boxJPEG(_ entry: TextMessageEntry) -> Data? {
        boxJPEG(entry.text, paper: entry.paper, ink: entry.ink, face: entry.face, size: entry.size.map { CGFloat($0) },
                offset: entry.offset, angle: entry.angle, photo: entry.photo.flatMap { TextBackgrounds.image($0) })
    }
}

/// Photos picked as message backgrounds: kept as square 480 px JPEGs in Application Support, by file name.
enum TextBackgrounds {
    private static let folder: URL? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("TextBackgrounds", isDirectory: true)
    private static var cache: [String: UIImage] = [:]

    /// Crops the picked photo to a centred square, keeps it, and returns its name.
    static func save(_ data: Data) -> String? {
        guard let folder, let source = UIImage(data: data) else { return nil }
        let side: CGFloat = 480
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let k = max(side / source.size.width, side / source.size.height)
            let w = source.size.width * k, h = source.size.height * k
            source.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        guard let jpeg = square.jpegData(compressionQuality: 0.9) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".jpg"
        guard (try? jpeg.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return nil }
        cache[name] = square
        return name
    }

    static func image(_ name: String) -> UIImage? {
        if let hit = cache[name] { return hit }
        guard let folder, let img = UIImage(contentsOfFile: folder.appendingPathComponent(name).path) else { return nil }
        cache[name] = img
        return img
    }

    /// The photo's average colour (for black or white words).
    static func average(_ image: UIImage) -> UInt32 {
        var px = [UInt8](repeating: 0, count: 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = image.cgImage else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return 0x000000 }
        return UInt32(px[0]) << 16 | UInt32(px[1]) << 8 | UInt32(px[2])
    }
}

/// Library > Text: write a message, pick a font and colours, see it as the box will, show it.
struct TextPageContent: View {
    @Environment(\.uiScale) private var ui
    /// Sends the message's 240x240 JPEG to the box (like a photo) and goes back to Now.
    let onShow: (Data) -> Void

    @ObservedObject private var store = TextMessageStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var paper: UInt32 = 0x000000
    @State private var face = TextFace.app
    /// nil = automatic black or white.
    @State private var ink: UInt32?
    /// Letter size on the box (panel pixels); nil = Auto, the biggest that fits.
    @State private var size: Double?
    /// Words moved from the centre (panel pixels), by dragging them on the preview.
    @State private var offset: CGSize = .zero
    @State private var dragFrom: CGSize?
    /// Turned clockwise by this many degrees (two-finger twist on the preview).
    @State private var angle: Double = 0
    @State private var angleFrom: Double?
    @State private var sizeFrom: Double?
    /// A photo behind the words (its file in `TextBackgrounds`), instead of the plain colour.
    @State private var photo: String?
    @State private var photoPick: PhotosPickerItem?
    /// The one setting that is open (owner, 2026-12-06: "you shouldn't have to scroll ... click so things expand").
    @State private var openPart: TextPart?
    @State private var recentOpen = false
    @FocusState private var editing: Bool

    enum TextPart: String, CaseIterable, Identifiable {
        case size = "Size", font = "Font", words = "Words", background = "Background"
        var id: String { rawValue }
    }

    private var words: String { TextRenderer.trimmed(text) }
    private var lineCount: Int { text.components(separatedBy: "\n").count }
    private var photoImage: UIImage? { photo.flatMap { TextBackgrounds.image($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The exact picture the box gets, pinned: only what is under it scrolls. Drag the words to move them.
            preview
                .padding(.bottom, 10)
            ScrollView {
                scrolledPart
                    .padding(.bottom, 32)
            }
            .bouncesOnlyWhenNeeded()
            .scrollDismissesKeyboard(.never)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.9), value: openPart)
        // Tapping anywhere off the field closes the keyboard (owner, 2026-12-05: it only closed with Done).
        // A background takes only taps nothing in front of it handled, so buttons and the field still work.
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { editing = false }
        )
        .onChange(of: photoPick) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let name = TextBackgrounds.save(data) {
                    await MainActor.run {
                        photo = name
                        photoPick = nil
                    }
                }
            }
        }
    }

    private var scrolledPart: some View {
        VStack(alignment: .leading, spacing: 0) {
            messageField

            // Four tabs; one opens at a time under them, so the page fits without scrolling.
            HStack(spacing: 6) {
                ForEach(TextPart.allCases) { part in partTab(part) }
            }
            .padding(.top, 14)

            if let part = openPart {
                partPanel(part)
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Button {
                guard !words.isEmpty,
                      let jpeg = TextRenderer.boxJPEG(words, paper: paper, ink: ink, face: face,
                                                      size: size.map { CGFloat($0) }, offset: offset,
                                                      angle: angle, photo: photoImage) else { return }
                editing = false
                store.add(text: words, paper: paper, face: face, ink: ink, size: size, offset: offset, angle: angle, photo: photo)
                onShow(jpeg)
            } label: {
                Text("Show on box")
                    .themeText(.button)
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 52 * ui)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            }
            .buttonStyle(ThemedPressStyle())
            .disabled(words.isEmpty)
            .opacity(words.isEmpty ? 0.4 : 1)
            .padding(.top, 14)

            if !store.entries.isEmpty {
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { recentOpen.toggle() } } label: {
                    HStack {
                        StatsEyebrow(text: "RECENT \u{00B7} \(store.entries.count)")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12 * ui, weight: .semibold))
                            .foregroundStyle(theme.inkFaint)
                            .rotationEffect(.degrees(recentOpen ? 180 : 0))
                    }
                    .frame(minHeight: 44 * ui)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .accessibilityValue(recentOpen ? "Open" : "Closed")
                if recentOpen {
                    StatsPanel {
                        ForEach(store.entries) { entry in
                            if entry.id != store.entries.first?.id { StatsPanelRule() }
                            recentRow(entry)
                        }
                    }
                    .transition(.opacity)
                    BoxFootnote(text: "Tap one to show it again. Touch and hold to edit or delete it.")
                        .padding(.top, 8)
                }
            }
        }
    }

    private var messageField: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write anything")
                        .themeText(.row)
                        .foregroundStyle(theme.inkFaint)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .scrollContentBackground(.hidden)
                    .focused($editing)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(height: 72 * ui)
                    .accessibilityLabel("Message for your box")
                    .accessibilityValue("\(text.count) of \(TextRenderer.maxCharacters) characters")
            }
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
            .onChange(of: text) { newValue in
                let clamped = TextRenderer.clamp(newValue)
                if clamped != newValue { text = clamped }
            }
            HStack {
                Text("\(text.count) / \(TextRenderer.maxCharacters) · " + (
                    text.count >= TextRenderer.maxCharacters ? "limit reached"
                        : lineCount >= TextRenderer.maxLines ? "\(TextRenderer.maxLines) lines at most"
                        : offset == .zero && angle == 0 && size == nil ? "drag \u{00B7} pinch \u{00B7} twist" : "changed"))
                    .themeText(.eyebrow)
                    .monospacedDigit()
                    .foregroundStyle(text.count >= TextRenderer.maxCharacters ? theme.destructive : theme.inkFaint)
                Spacer(minLength: 8)
                if editing {
                    Button { editing = false } label: {
                        Text("Done")
                            .themeText(.rowValue)
                            .foregroundStyle(theme.ink)
                            .frame(minWidth: 44 * ui, minHeight: 28 * ui, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Closes the keyboard")
                } else if offset != .zero || angle != 0 || size != nil {
                    Button { withAnimation(.easeOut(duration: 0.2)) { offset = .zero; angle = 0; size = nil } } label: {
                        Text("Reset")
                            .themeText(.rowValue)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .frame(minWidth: 44 * ui, minHeight: 28 * ui)
                            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.destructive))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Puts the words back in the middle, upright, at the automatic size")
                }
            }
        }
    }

    private var preview: some View {
        Image(uiImage: TextRenderer.image(text, paper: paper, ink: ink, face: face,
                                          size: size.map { CGFloat($0) }, offset: offset, angle: angle, photo: photoImage, scale: 3))
            .resizable()
            .interpolation(.high)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 200 * ui)
            .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
            .overlay {
                GeometryReader { g in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { v in
                                    editing = false
                                    let from = dragFrom ?? offset
                                    if dragFrom == nil { dragFrom = offset }
                                    let k = TextRenderer.side / max(1, g.size.width)
                                    offset = TextRenderer.clampedOffset(
                                        words, face: face, size: size.map { CGFloat($0) },
                                        offset: CGSize(width: from.width + v.translation.width * k,
                                                       height: from.height + v.translation.height * k),
                                        angle: angle)
                                }
                                .onEnded { _ in dragFrom = nil }
                                .simultaneously(with: RotationGesture()
                                    .onChanged { r in
                                        editing = false
                                        let from = angleFrom ?? angle
                                        if angleFrom == nil { angleFrom = angle }
                                        var a = (from + r.degrees).truncatingRemainder(dividingBy: 360)
                                        if a > 180 { a -= 360 } else if a <= -180 { a += 360 }
                                        angle = abs(a) < 4 ? 0 : a.rounded()
                                    }
                                    .onEnded { _ in angleFrom = nil })
                                .simultaneously(with: MagnificationGesture()
                                    .onChanged { m in
                                        editing = false
                                        let base = sizeFrom ?? Double(TextRenderer.pointSize(words, face: face, size: size.map { CGFloat($0) }))
                                        if sizeFrom == nil { sizeFrom = base }
                                        size = min(Double(TextRenderer.maxPoint), max(Double(TextRenderer.minPoint), (base * Double(m)).rounded()))
                                    }
                                    .onEnded { _ in sizeFrom = nil })
                        )
                        .onTapGesture { editing = false }
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel(words.isEmpty ? "Empty preview" : "Preview: \(words)")
            .accessibilityAction(named: "Centre the words") { offset = .zero }
    }

    /// A tab: its name and what is set now; tap to open it (or close it again).
    private func partTab(_ part: TextPart) -> some View {
        let on = openPart == part
        return Button {
            editing = false
            openPart = on ? nil : part
        } label: {
            VStack(spacing: 3) {
                Text(part.rawValue.uppercased())
                    .themeText(.eyebrow)
                    .foregroundStyle(on ? theme.ink : theme.inkFaint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                tabValue(part)
                    .frame(height: 18 * ui)
            }
            .frame(maxWidth: .infinity, minHeight: 52 * ui)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(on ? theme.artSurface : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(on ? theme.ink : theme.rule, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(part.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(on ? "Closes it" : "Opens it")
    }

    @ViewBuilder
    private func tabValue(_ part: TextPart) -> some View {
        switch part {
        case .size:
            Text(size.map { "\(Int($0))" } ?? "Auto")
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
        case .font:
            Text(face.isMeme ? "AA" : "Aa")
                .font(Font(face.uiFont(16 * ui)))
                .foregroundStyle(theme.ink)
        case .words:
            Rectangle()
                .fill(Color(hex: TextRenderer.resolvedInk(ink, paper: paper, face: face)))
                .frame(width: 16 * ui, height: 16 * ui)
                .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
        case .background:
            if let img = photoImage {
                Image(uiImage: img).resizable().scaledToFill()
                    .frame(width: 16 * ui, height: 16 * ui).clipped()
                    .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
            } else {
                Rectangle()
                    .fill(Color(hex: paper))
                    .frame(width: 16 * ui, height: 16 * ui)
                    .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private func partPanel(_ part: TextPart) -> some View {
        switch part {
        case .size:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Button { size = nil } label: {
                        Text("Auto")
                            .themeText(.eyebrow)
                            .foregroundStyle(size == nil ? theme.onPrimary : theme.ink)
                            .frame(width: 52 * ui, height: 32 * ui)
                            .background(RoundedRectangle(cornerRadius: 2).fill(size == nil ? theme.primaryFill : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(size == nil ? Color.clear : theme.rule, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Automatic size")
                    .accessibilityAddTraits(size == nil ? .isSelected : [])
                    Text("A")
                        .font(.system(size: 12 * ui, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                    Slider(value: Binding(
                        get: { size ?? Double(TextRenderer.pointSize(words, face: face, size: nil)) },
                        set: { size = $0.rounded() }
                    ), in: Double(TextRenderer.minPoint)...Double(TextRenderer.maxPoint))
                    .tint(theme.sliderTint)
                    .accessibilityLabel("Letter size")
                    Text("A")
                        .font(.system(size: 20 * ui, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                }
            }
        case .font:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TextFace.allCases) { option in fontChip(option) }
                }
                .padding(1)
            }
        case .words:
            // Only colours the box shows exactly (`ScreenPalette`, owner 2026-12-06).
            ScreenColourGrid(label: "Words", selected: ink, auto: { ink = nil }, autoOn: ink == nil) { ink = $0 }
        case .background:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    PhotosPicker(selection: $photoPick, matching: .images) {
                        Label(photo == nil ? "Use a photo" : "Another photo", systemImage: "photo")
                            .themeText(.rowValue)
                            .foregroundStyle(theme.ink)
                            .frame(minHeight: 36 * ui)
                            .padding(.horizontal, 12)
                            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Puts one of your photos behind the words")
                    if photo != nil {
                        Button { photo = nil } label: {
                            Text("Remove photo")
                                .themeText(.rowValue)
                                .foregroundStyle(theme.destructive)
                                .frame(minHeight: 36 * ui)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                ScreenColourGrid(label: "Background", selected: photo == nil ? paper : nil) {
                    paper = $0
                    photo = nil
                }
            }
        }
    }

    private func swatch(_ hex: UInt32, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Rectangle()
                .fill(Color(hex: hex))
                .frame(width: 30 * ui, height: 30 * ui)
                .overlay(Rectangle().stroke(on ? theme.ink : theme.rule, lineWidth: on ? 2 : 1))
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: "%@ %06X", label, hex))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// "Aa" drawn in the font itself, its name under it.
    private func fontChip(_ option: TextFace) -> some View {
        let on = option == face
        return Button { face = option } label: {
            VStack(spacing: 4) {
                Text(option.isMeme ? "AA" : "Aa")
                    .font(Font(option.uiFont(22)))
                    .foregroundStyle(theme.ink)
                Text(option.name)
                    .themeText(.eyebrow)
                    .foregroundStyle(on ? theme.ink : theme.inkFaint)
                    .lineLimit(1)
            }
            .frame(width: 72 * ui, height: 64 * ui)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(on ? theme.artSurface : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(on ? theme.ink : theme.rule, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Font: \(option.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func recentRow(_ entry: TextMessageEntry) -> some View {
        Button {
            if let jpeg = TextRenderer.boxJPEG(entry) {
                store.add(text: entry.text, paper: entry.paper, face: entry.face, ink: entry.ink, size: entry.size,
                          offset: entry.offset, angle: entry.angle, photo: entry.photo)
                onShow(jpeg)
            }
        } label: {
            HStack(spacing: 12) {
                Image(uiImage: TextRenderer.image(entry.text, paper: entry.paper, ink: entry.ink, face: entry.face,
                                          size: entry.size.map { CGFloat($0) }, offset: entry.offset,
                                          angle: entry.angle, photo: entry.photo.flatMap { TextBackgrounds.image($0) }, scale: 0.25))
                    .resizable()
                    .frame(width: 40 * ui, height: 40 * ui)
                    .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
                    .accessibilityHidden(true)
                Text(entry.text.replacingOccurrences(of: "\n", with: " "))
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12 * ui, weight: .semibold))
                    .foregroundStyle(theme.inkFaint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel("Show again: \(entry.text)")
        .contextMenu {
            Button {
                text = entry.text; paper = entry.paper; face = entry.face; ink = entry.ink; size = entry.size
                offset = entry.offset; angle = entry.angle
                photo = entry.photo
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) { store.remove(entry) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

// MARK: - Box-safe colours

/// The colours words, backgrounds and QR codes can use (owner, 2026-12-06: "only have colors we can accurately
/// show"). Each is snapped to the panel's RGB565 grid, so the box draws it as one flat colour with no dithering
/// and it looks the same here as there.
enum ScreenPalette {
    struct Swatch: Hashable {
        let name: String
        let hex: UInt32
    }

    /// The nearest colour the panel can show exactly (5 bits red, 6 green, 5 blue).
    static func snap(_ hex: UInt32) -> UInt32 {
        let r = (hex >> 16) & 0xFF, g = (hex >> 8) & 0xFF, b = hex & 0xFF
        let r5 = (r * 31 + 127) / 255, g6 = (g * 63 + 127) / 255, b5 = (b * 31 + 127) / 255
        let R = (r5 << 3) | (r5 >> 2), G = (g6 << 2) | (g6 >> 4), B = (b5 << 3) | (b5 >> 2)
        return (R << 16) | (G << 8) | B
    }

    static let swatches: [Swatch] = [
        ("Black", 0x000000), ("Charcoal", 0x3A3A3A), ("Grey", 0x7A7A7A), ("Silver", 0xBDBDBD), ("White", 0xFFFFFF), ("Cream", 0xF5EBDC),
        ("Red", 0xFF3B30), ("Orange", 0xFF9500), ("Yellow", 0xFFCC00), ("Green", 0x34C759), ("Teal", 0x00C7BE), ("Blue", 0x0A84FF),
        ("Indigo", 0x5E5CE6), ("Purple", 0xBF5AF2), ("Pink", 0xFF375F), ("Brown", 0xA2845E), ("Navy", 0x1C3D5A), ("Forest", 0x0B5D3B),
        ("Rose", 0xFFB3B3), ("Peach", 0xFFE0A3), ("Mint", 0xB8F2C2), ("Sky", 0xA8D8FF), ("Lilac", 0xD9C2FF), ("Blush", 0xFFC2E0),
    ].map { Swatch(name: $0.0, hex: snap($0.1)) }

    /// The basic colours the Text and QR grids offer (owner, 2026-12-06), flat on the panel so they show well.
    static let basics: [Swatch] = [
        ("Black", 0x000000), ("White", 0xFFFFFF), ("Red", 0xFF3B30), ("Orange", 0xFF9500), ("Yellow", 0xFFCC00),
        ("Green", 0x34C759), ("Blue", 0x0A84FF), ("Purple", 0xBF5AF2), ("Pink", 0xFF375F),
    ].map { Swatch(name: $0.0, hex: snap($0.1)) }

    /// A stored colour from before the palette (or off-grid): the swatch it is closest to counts as picked.
    static func matches(_ stored: UInt32?, _ swatch: UInt32) -> Bool {
        guard let stored else { return false }
        return snap(stored) == swatch
    }
}

/// The same layout as the light colours (owner, 2026-12-06: "the color feature on the text option should be
/// the same like the rest of the app"): basic colours the box shows well, five to a row, then a wheel square
/// that opens the colour wheel. The wheel's colour is kept as your own colour (per grid), shown in that square,
/// and picked by tapping the square again. An optional leading "Auto" square (words).
struct ScreenColourGrid: View {
    @Environment(\.uiScale) private var ui
    let label: String
    let selected: UInt32?
    var auto: (() -> Void)? = nil
    var autoOn = false
    let onPick: (UInt32) -> Void
    @Environment(\.theme) private var theme
    @AppStorage private var customRaw: Int
    @State private var wheelOpen = false

    init(label: String, selected: UInt32?, auto: (() -> Void)? = nil, autoOn: Bool = false,
         onPick: @escaping (UInt32) -> Void) {
        self.label = label
        self.selected = selected
        self.auto = auto
        self.autoOn = autoOn
        self.onPick = onPick
        _customRaw = AppStorage(wrappedValue: 0x0A84FF, "screenCustomColour.\(label)")
    }

    private var custom: UInt32 { ScreenPalette.snap(UInt32(customRaw) & 0xFFFFFF) }
    private var basics: [ScreenPalette.Swatch] { auto == nil ? ScreenPalette.basics : Array(ScreenPalette.basics.prefix(8)) }
    private var customOn: Bool {
        !autoOn && ScreenPalette.matches(selected, custom) && !basics.contains { ScreenPalette.matches(selected, $0.hex) }
    }

    var body: some View {
        // Same evenly filled 5-wide grid as the shared picker (LightPaletteGrid): 10 cells, two full rows.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
            if let auto {
                Button(action: auto) {
                    Text("Auto")
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(RoundedRectangle(cornerRadius: 2)
                            .stroke(autoOn ? theme.ink : theme.rule, lineWidth: autoOn ? 2 : 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel("\(label): automatic")
                .accessibilityAddTraits(autoOn ? .isSelected : [])
            }
            ForEach(basics, id: \.hex) { swatch in
                let on = !autoOn && ScreenPalette.matches(selected, swatch.hex)
                Button { onPick(swatch.hex) } label: {
                    LightSquare(hex: swatch.hex, selected: on, fill: true)
                }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel("\(label): \(swatch.name)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            wheelSquare
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .sheet(isPresented: $wheelOpen) {
            LEDColourWheelSheet(title: "\(label): your colour", initialHex: custom, onChange: { hex in
                customRaw = Int(ScreenPalette.snap(hex))
                onPick(ScreenPalette.snap(hex))
            }, forScreen: true)
            .environment(\.theme, theme)
            .preferredColorScheme(theme.colorScheme)
        }
    }

    /// Your own colour in a small wheel: tap to use it, tap again (or touch and hold) to change it.
    private var wheelSquare: some View {
        Button {
            if customOn { wheelOpen = true } else { onPick(custom) }
        } label: {
            ZStack {
                AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6)
                                    .map { Color(hue: $0, saturation: 1, brightness: 1) },
                                center: .center)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: custom))
                    .frame(width: 22 * ui, height: 22 * ui)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5))
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(customOn ? theme.ink : theme.rule,
                                                              lineWidth: customOn ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in wheelOpen = true })
        .accessibilityLabel("\(label): your colour")
        .accessibilityHint(customOn ? "Opens the colour wheel" : "Uses your colour. Tap again to change it")
        .accessibilityAddTraits(customOn ? .isSelected : [])
    }
}
