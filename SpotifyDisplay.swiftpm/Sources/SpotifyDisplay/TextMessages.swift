import SwiftUI
import UIKit

// Text on the box (owner, 2026-12-04: "write any message ... we need a max character limit so its legible").
// The message is drawn here as a 240x240 picture and sent like a photo: no BLE change.

/// A message shown before, kept so it can be sent again.
struct TextMessageEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    /// Background colour (RGB hex); the words are black or white, whichever reads better on it.
    var paper: UInt32
    var created = Date()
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

    /// Newest first; the same words and colour again move to the top instead of being listed twice.
    func add(text: String, paper: UInt32) {
        entries.removeAll { $0.text == text && $0.paper == paper }
        entries.insert(TextMessageEntry(text: text, paper: paper), at: 0)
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
    /// 80 characters on at most 6 lines always fit at `minPoint` or larger (about 14 characters a line).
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
    static func ink(on paper: UInt32) -> UInt32 {
        func lin(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let l = 0.2126 * lin(paper >> 16 & 0xFF) + 0.7152 * lin(paper >> 8 & 0xFF) + 0.0722 * lin(paper & 0xFF)
        // Contrast against black vs white: pick the larger.
        return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? 0x000000 : 0xFFFFFF
    }

    private static func font(_ size: CGFloat) -> UIFont {
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: BrandFonts.display,
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold],
        ])
        let f = UIFont(descriptor: descriptor, size: size)
        return f.familyName == BrandFonts.display ? f : .systemFont(ofSize: size, weight: .bold)
    }

    private static func attributed(_ text: String, size: CGFloat, ink: UIColor) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = 0.95
        return NSAttributedString(string: text, attributes: [.font: font(size), .foregroundColor: ink, .paragraphStyle: para])
    }

    /// The largest point size whose text fits the square (binary search, whole points).
    static func fittingSize(_ text: String) -> CGFloat {
        let box = side - inset * 2
        var lo = minPoint, hi = maxPoint
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded(.down)
            let r = attributed(text, size: mid, ink: .black)
                .boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if r.height <= box && r.width <= box + 0.5 { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The picture the box shows (scale 1 = 240 px), or bigger for a crisp preview.
    static func image(_ text: String, paper: UInt32, scale: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            QRRenderer.color(paper).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let words = trimmed(text)
            guard !words.isEmpty else { return }
            let s = attributed(words, size: fittingSize(words), ink: QRRenderer.color(ink(on: paper)))
            let box = side - inset * 2
            let r = s.boundingRect(with: CGSize(width: box, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            s.draw(with: CGRect(x: inset, y: (side - r.height) / 2, width: box, height: r.height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
    }

    static func boxJPEG(_ text: String, paper: UInt32) -> Data? {
        image(text, paper: paper).jpegData(compressionQuality: 0.95)
    }
}

/// Library > Text: write a message, see it as the box will, show it; earlier messages under it.
struct TextPageContent: View {
    /// Sends the message's 240x240 JPEG to the box (like a photo) and goes back to Now.
    let onShow: (Data) -> Void

    @ObservedObject private var store = TextMessageStore.shared
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var paper: UInt32 = 0x000000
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
                    Text(text.count >= TextRenderer.maxCharacters ? "Limit reached · short words read best"
                         : lineCount >= TextRenderer.maxLines ? "\(TextRenderer.maxLines) lines at most" : "Bigger when shorter")
                    Spacer()
                    Text("\(text.count) / \(TextRenderer.maxCharacters)")
                        .monospacedDigit()
                }
                .themeText(.eyebrow)
                .foregroundStyle(text.count >= TextRenderer.maxCharacters ? theme.destructive : theme.inkFaint)
            }

            // The exact picture the box gets, shown larger.
            Image(uiImage: TextRenderer.image(text, paper: paper, scale: 3))
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 240)
                .overlay(Rectangle().stroke(theme.rule, lineWidth: 1))
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .accessibilityLabel(words.isEmpty ? "Empty preview" : "Preview: \(words)")

            BoxSection(label: "Background") {
                HStack(spacing: 8) {
                    ForEach(TextRenderer.palette.indices, id: \.self) { i in
                        let hex = TextRenderer.palette[i]
                        Button { paper = hex } label: {
                            Rectangle()
                                .fill(Color(hex: hex))
                                .frame(width: 30, height: 30)
                                .overlay(Rectangle().stroke(paper == hex ? theme.ink : theme.rule, lineWidth: paper == hex ? 2 : 1))
                                .padding(3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(format: "Background %06X", hex))
                        .accessibilityAddTraits(paper == hex ? .isSelected : [])
                    }
                }
            }

            Button {
                guard !words.isEmpty, let jpeg = TextRenderer.boxJPEG(words, paper: paper) else { return }
                editing = false
                store.add(text: words, paper: paper)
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
    }

    private func recentRow(_ entry: TextMessageEntry) -> some View {
        Button {
            if let jpeg = TextRenderer.boxJPEG(entry.text, paper: entry.paper) {
                store.add(text: entry.text, paper: entry.paper)
                onShow(jpeg)
            }
        } label: {
            HStack(spacing: 12) {
                Image(uiImage: TextRenderer.image(entry.text, paper: entry.paper, scale: 0.25))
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
            Button { text = entry.text; paper = entry.paper } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { store.remove(entry) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
