import SwiftUI
import UIKit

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
    func add(text: String, paper: UInt32, face: TextFace, ink: UInt32?, size: Double?) {
        entries.removeAll { $0.text == text && $0.paper == paper && $0.face == face && $0.ink == ink && $0.size == size }
        entries.insert(TextMessageEntry(text: text, paper: paper, font: face, ink: ink, size: size), at: 0)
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
    static let maxPoint: CGFloat = 96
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

    /// The largest point size whose text fits the square (binary search, whole points).
    static func fittingSize(_ text: String, face: TextFace) -> CGFloat {
        let box = side - inset * 2
        var lo = minPoint, hi = maxPoint
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded(.down)
            let r = attributed(text, size: mid, ink: 0, face: face)
                .boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if r.height <= box && r.width <= box + 0.5 { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The picture the box shows (scale 1 = 240 px), or bigger for a crisp preview.
    /// Letter size actually drawn: the chosen one (never below `minPoint`), made smaller only if the
    /// message would not fit the square at it; nil = the biggest that fits.
    static func pointSize(_ words: String, face: TextFace, size: CGFloat?) -> CGFloat {
        let fit = fittingSize(words, face: face)
        guard let size else { return fit }
        return min(max(minPoint, size), fit)
    }

    static func image(_ text: String, paper: UInt32, ink: UInt32? = nil, face: TextFace = .app,
                      size: CGFloat? = nil, scale: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            QRRenderer.color(paper).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let words = trimmed(text)
            guard !words.isEmpty else { return }
            let s = attributed(words, size: pointSize(words, face: face, size: size),
                               ink: resolvedInk(ink, paper: paper, face: face), face: face)
            let box = side - inset * 2
            let r = s.boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            s.draw(with: CGRect(x: inset, y: (side - r.height) / 2, width: box, height: r.height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }

    static func boxJPEG(_ text: String, paper: UInt32, ink: UInt32?, face: TextFace, size: CGFloat?) -> Data? {
        image(text, paper: paper, ink: ink, face: face, size: size).jpegData(compressionQuality: 0.95)
    }

    static func boxJPEG(_ entry: TextMessageEntry) -> Data? {
        boxJPEG(entry.text, paper: entry.paper, ink: entry.ink, face: entry.face, size: entry.size.map { CGFloat($0) })
    }
}

/// Library > Text: write a message, pick a font and colours, see it as the box will, show it.
struct TextPageContent: View {
    /// Sends the message's 240x240 JPEG to the box (like a photo) and goes back to Now.
    let onShow: (Data) -> Void

    @ObservedObject private var store = TextMessageStore.shared
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var paper: UInt32 = 0x000000
    @State private var face = TextFace.app
    /// nil = automatic black or white.
    @State private var ink: UInt32?
    /// Letter size on the box (panel pixels); nil = Auto, the biggest that fits.
    @State private var size: Double?
    @FocusState private var editing: Bool

    private var words: String { TextRenderer.trimmed(text) }
    private var lineCount: Int { text.components(separatedBy: "\n").count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoxSection(label: "Message", top: 0) {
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
                        .frame(minHeight: 96)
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
                            : size == nil ? "bigger when shorter" : "your size"))
                        .themeText(.eyebrow)
                        .monospacedDigit()
                        .foregroundStyle(text.count >= TextRenderer.maxCharacters ? theme.destructive : theme.inkFaint)
                    Spacer(minLength: 8)
                    if editing {
                        Button { editing = false } label: {
                            Text("Done")
                                .themeText(.rowValue)
                                .foregroundStyle(theme.ink)
                                .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Closes the keyboard")
                    }
                }
            }

            // The exact picture the box gets, shown larger.
            Image(uiImage: TextRenderer.image(text, paper: paper, ink: ink, face: face,
                                              size: size.map { CGFloat($0) }, scale: 3))
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 240)
                .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .accessibilityLabel(words.isEmpty ? "Empty preview" : "Preview: \(words)")
                .onTapGesture { editing = false }

            BoxSection(label: "Size") {
                HStack(spacing: 12) {
                    Button { size = nil } label: {
                        Text("Auto")
                            .themeText(.eyebrow)
                            .foregroundStyle(size == nil ? theme.onPrimary : theme.ink)
                            .frame(width: 52, height: 32)
                            .background(RoundedRectangle(cornerRadius: 2).fill(size == nil ? theme.primaryFill : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(size == nil ? Color.clear : theme.rule, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Automatic size")
                    .accessibilityAddTraits(size == nil ? .isSelected : [])
                    Text("A")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                    Slider(value: Binding(
                        get: { size ?? Double(TextRenderer.pointSize(words, face: face, size: nil)) },
                        set: { size = $0.rounded() }
                    ), in: Double(TextRenderer.minPoint)...Double(TextRenderer.maxPoint))
                    .tint(theme.sliderTint)
                    .accessibilityLabel("Letter size")
                    Text("A")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                }
                if let size, !words.isEmpty,
                   TextRenderer.pointSize(words, face: face, size: CGFloat(size)) < CGFloat(size) {
                    BoxFootnote(text: "Made smaller so the whole message fits.")
                }
            }

            BoxSection(label: "Font") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(TextFace.allCases) { option in fontChip(option) }
                    }
                    .padding(1)
                }
            }

            BoxSection(label: "Words") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button { ink = nil } label: {
                            Text("Auto")
                                .themeText(.eyebrow)
                                .foregroundStyle(theme.ink)
                                .frame(width: 44, height: 30)
                                .overlay(Rectangle().stroke(ink == nil ? theme.ink : theme.rule, lineWidth: ink == nil ? 2 : 1))
                                .padding(3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Automatic words colour")
                        .accessibilityAddTraits(ink == nil ? .isSelected : [])
                        ForEach(TextRenderer.palette.indices, id: \.self) { i in
                            let hex = TextRenderer.palette[i]
                            swatch(hex, on: ink == hex, label: "Words") { ink = hex }
                        }
                    }
                }
            }

            BoxSection(label: "Background") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(TextRenderer.palette.indices, id: \.self) { i in
                            let hex = TextRenderer.palette[i]
                            swatch(hex, on: paper == hex, label: "Background") { paper = hex }
                        }
                    }
                }
            }

            Button {
                guard !words.isEmpty,
                      let jpeg = TextRenderer.boxJPEG(words, paper: paper, ink: ink, face: face,
                                                      size: size.map { CGFloat($0) }) else { return }
                editing = false
                store.add(text: words, paper: paper, face: face, ink: ink, size: size)
                onShow(jpeg)
            } label: {
                Text("Show on box")
                    .themeText(.button)
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            }
            .buttonStyle(ThemedPressStyle())
            .disabled(words.isEmpty)
            .opacity(words.isEmpty ? 0.4 : 1)
            .padding(.top, 18)

            if !store.entries.isEmpty {
                BoxSection(label: "Recent · \(store.entries.count)") {
                    StatsPanel {
                        ForEach(store.entries) { entry in
                            if entry.id != store.entries.first?.id { StatsPanelRule() }
                            recentRow(entry)
                        }
                    }
                }
                BoxFootnote(text: "Tap one to show it again. Touch and hold to edit or delete it.")
                    .padding(.top, 10)
            }
        }
        // Tapping anywhere off the field closes the keyboard (owner, 2026-12-05: it only closed with Done).
        // A background takes only taps nothing in front of it handled, so buttons and the field still work.
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { editing = false }
        )
    }

    private func swatch(_ hex: UInt32, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Rectangle()
                .fill(Color(hex: hex))
                .frame(width: 30, height: 30)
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
            .frame(width: 72, height: 64)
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
                store.add(text: entry.text, paper: entry.paper, face: entry.face, ink: entry.ink, size: entry.size)
                onShow(jpeg)
            }
        } label: {
            HStack(spacing: 12) {
                Image(uiImage: TextRenderer.image(entry.text, paper: entry.paper, ink: entry.ink, face: entry.face,
                                          size: entry.size.map { CGFloat($0) }, scale: 0.25))
                    .resizable()
                    .frame(width: 40, height: 40)
                    .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
                    .accessibilityHidden(true)
                Text(entry.text.replacingOccurrences(of: "\n", with: " "))
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.inkFaint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel("Show again: \(entry.text)")
        .contextMenu {
            Button { text = entry.text; paper = entry.paper; face = entry.face; ink = entry.ink; size = entry.size } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) { store.remove(entry) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
