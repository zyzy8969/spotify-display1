import SwiftUI
import UIKit
import CoreImage

// QR codes (owner, 2026-12-05; Figma "Features C · QR codes", frames 20-23): paste a link, get a code that
// never expires (the link is inside the code, made on the phone; no redirect service), with the box's
// mark in the middle. Saved on the phone, shown in the app, sent to the box like a photo (no BLE change),
// saved to Photos or shared.

// MARK: - Store

struct QRCodeEntry: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var link: String
    var created: Date
    /// Colours (owner, 2026-12-05: "change colors, maybe the inside of the box colors, or inverted").
    /// Nil = classic black on white (codes saved before styles existed).
    var style: QRStyle?
}

/// A code's colours: modules, background, and the box mark in the middle (its outline and its inside).
struct QRStyle: Codable, Equatable {
    var dark: UInt32 = 0x000000
    var light: UInt32 = 0xFFFFFF
    /// The mark's outline and dot; nil = the code colour.
    var mark: UInt32? = nil
    /// Inside the mark; nil = the background.
    var markInside: UInt32? = nil

    static let classic = QRStyle()

    /// Code and background swapped (the mark follows unless it has its own colours).
    var swapped: QRStyle {
        var s = self
        s.dark = light
        s.light = dark
        return s
    }

    /// Scanners need clear contrast between code and background: under 3:1 the page warns.
    var lowContrast: Bool {
        func lum(_ hex: UInt32) -> Double {
            func ch(_ v: UInt32) -> Double {
                let c = Double(v) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(hex >> 16 & 0xFF) + 0.7152 * ch(hex >> 8 & 0xFF) + 0.0722 * ch(hex & 0xFF)
        }
        let a = lum(dark), b = lum(light)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05) < 3
    }

    /// Light modules on a dark background: some older scanner apps can't read these (the iPhone camera can).
    var isInverted: Bool {
        func sum(_ hex: UInt32) -> UInt32 { (hex >> 16 & 0xFF) + (hex >> 8 & 0xFF) + (hex & 0xFF) }
        return sum(dark) > sum(light)
    }
}

@MainActor
final class QRCodeStore: ObservableObject {
    static let shared = QRCodeStore()

    @Published private(set) var entries: [QRCodeEntry] = []

    private let fileURL: URL? = {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("QRCodes.v1.json")
    }()

    private init() {
        if let url = fileURL, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([QRCodeEntry].self, from: data) {
            entries = saved
        }
    }

    @discardableResult
    func add(title: String, link: String, style: QRStyle = .classic) -> QRCodeEntry {
        let entry = QRCodeEntry(id: UUID(), title: title, link: link, created: Date(),
                                style: style == .classic ? nil : style)
        entries.insert(entry, at: 0)
        save()
        return entry
    }

    func remove(_ entry: QRCodeEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    private func save() {
        guard let url = fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Rendering

enum QRRenderer {
    /// Modules across the code for `link` (quiet zone not included), nil if it can't be encoded.
    static func moduleCount(_ link: String) -> Int? {
        matrix(link).map { $0.count }
    }

    /// Box pixels per module at 240 px with a 2-module quiet zone. Under 3 px a phone struggles to scan
    /// the box's screen, so the page warns.
    static func boxPixelsPerModule(_ link: String) -> Int? {
        moduleCount(link).map { 240 / ($0 + 4) }
    }

    /// Black-on-white code, `side` points square (times `scale` pixels), with a quiet zone and the box
    /// mark in the middle (error correction H, so the ~20 % mark still scans). Whole-pixel modules.
    static func image(_ link: String, side: CGFloat, scale: CGFloat = 1, style: QRStyle = .classic) -> UIImage? {
        guard let rows = matrix(link) else { return nil }
        let n = rows.count
        let quiet = 2
        let total = n + 2 * quiet
        let pixels = Int(side * scale)
        let module = max(1, pixels / total)
        let codePixels = module * total
        let inset = CGFloat(pixels - codePixels) / 2

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: pixels, height: pixels)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(color(style.light).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            cg.setFillColor(color(style.dark).cgColor)
            for (y, row) in rows.enumerated() {
                for (x, on) in row.enumerated() where on {
                    cg.fill(CGRect(x: inset + CGFloat((x + quiet) * module),
                                   y: inset + CGFloat((y + quiet) * module),
                                   width: CGFloat(module), height: CGFloat(module)))
                }
            }
            drawMark(in: cg, centre: CGPoint(x: size.width / 2, y: size.height / 2),
                     side: CGFloat(n * module) * 0.2, module: CGFloat(module), style: style)
        }
    }

    /// The 240x240 JPEG the box shows (sent like a photo).
    static func boxJPEG(_ link: String, style: QRStyle = .classic) -> Data? {
        image(link, side: 240, style: style)?.jpegData(compressionQuality: 0.95)
    }

    static func color(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The brand mark (Figma "logo/mark"): a rounded square outline with a small filled square low right,
    /// black on a white pad that clears the modules under it.
    private static func drawMark(in cg: CGContext, centre: CGPoint, side: CGFloat, module: CGFloat, style: QRStyle) {
        let pad = CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
        cg.setFillColor(color(style.light).cgColor)
        cg.fill(pad.insetBy(dx: -module * 0.5, dy: -module * 0.5))
        let mark = pad.insetBy(dx: side * 0.1, dy: side * 0.1)
        let line = max(1, mark.width * 0.12)
        let ink = color(style.mark ?? style.dark).cgColor
        let outline = UIBezierPath(roundedRect: mark.insetBy(dx: line / 2, dy: line / 2), cornerRadius: mark.width * 0.18)
        if let inside = style.markInside {
            cg.setFillColor(color(inside).cgColor)
            cg.addPath(outline.cgPath)
            cg.fillPath()
        }
        cg.setStrokeColor(ink)
        cg.setLineWidth(line)
        cg.addPath(outline.cgPath)
        cg.strokePath()
        let dot = mark.width * 0.24
        cg.setFillColor(ink)
        cg.fill(CGRect(x: mark.maxX - line - dot * 1.35, y: mark.maxY - line - dot * 1.35, width: dot, height: dot))
    }

    /// The code's modules as rows of booleans (CoreImage, error correction H), without CI's own margin.
    private static func matrix(_ link: String) -> [[Bool]]? {
        guard !link.isEmpty, let data = link.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("H", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage,
              let cgImage = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent) else {
            return nil
        }
        let w = cgImage.width, h = cgImage.height
        guard w > 0, w == h else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let gray = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                       bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            gray.interpolationQuality = .none
            gray.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var rows: [[Bool]] = (0..<h).map { y in (0..<w).map { x in bytes[y * w + x] < 128 } }
        // CoreImage adds a white margin; trim rows and columns that are all white.
        while let first = rows.first, !first.contains(true) { rows.removeFirst() }
        while let last = rows.last, !last.contains(true) { rows.removeLast() }
        guard !rows.isEmpty else { return nil }
        let left = rows.map { $0.firstIndex(of: true) ?? Int.max }.min() ?? 0
        let right = rows.map { $0.lastIndex(of: true) ?? -1 }.max() ?? (w - 1)
        guard left <= right else { return nil }
        return rows.map { Array($0[left...right]) }
    }

    /// Turns what was typed into a link: adds https:// when there's no scheme.
    static func normalised(_ typed: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        let lower = t.lowercased()
        if t.contains("://") || lower.hasPrefix("mailto:") || lower.hasPrefix("tel:") { return t }
        return "https://" + t
    }

    /// A short name for a link: its host without "www.".
    static func defaultTitle(_ link: String) -> String {
        if let host = URL(string: link)?.host {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return link
    }
}

// MARK: - Library > QR (Figma 20)

struct QRPageContent: View {
    @Environment(\.uiScale) private var ui
    /// Sends the code's 240x240 JPEG to the box (like a photo) and goes back to Now.
    let onShow: (Data) -> Void

    @ObservedObject private var store = QRCodeStore.shared
    @Environment(\.theme) private var theme
    @State private var showNew = false
    @State private var opened: QRCodeEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatsPanel {
                BoxButtonRow(row: BoxRow(title: "+  New QR code")) { showNew = true }
            }
            if !store.entries.isEmpty {
                BoxSection(label: "Saved · \(store.entries.count)") {
                    StatsPanel {
                        ForEach(store.entries) { entry in
                            if entry.id != store.entries.first?.id { StatsPanelRule() }
                            Button { opened = entry } label: { savedRow(entry) }
                                .buttonStyle(ThemedPressStyle())
                                .contextMenu {
                                    Button(role: .destructive) { store.remove(entry) } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            BoxFootnote(text: "Codes never expire: the link is stored in the code itself, made on this phone. Touch and hold one to delete it.")
                .padding(.top, 10)
        }
        .sheet(isPresented: $showNew) {
            QRNewSheet(onShow: onShow)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        .sheet(item: $opened) { entry in
            QRDetailSheet(entry: entry, onShow: onShow)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }

    private func savedRow(_ entry: QRCodeEntry) -> some View {
        HStack(spacing: 12) {
            QRCodeView(link: entry.link, side: 44, style: entry.style ?? .classic)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(entry.link.replacingOccurrences(of: "https://", with: "").uppercased())
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 13 * ui, weight: .semibold))
                .foregroundStyle(theme.inkSoft)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.title), \(entry.link)")
        .accessibilityHint("Opens the code")
    }
}

/// A rendered code, crisp at any size (drawn at screen scale, never smoothed).
struct QRCodeView: View {
    let link: String
    let side: CGFloat
    var style: QRStyle = .classic
    @Environment(\.displayScale) private var displayScale
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let image = QRRenderer.image(link, side: side, scale: displayScale, style: style) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
            } else {
                Rectangle().fill(theme.rule)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}

// MARK: - New (Figma 21)

struct QRNewSheet: View {
    @Environment(\.uiScale) private var ui
    let onShow: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed = ""
    @State private var title = ""
    @State private var style = QRStyle.classic

    /// Drawn (faded) in the preview until a link is typed; never saved or sent.
    private static let exampleLink = "https://example.com"

    private var link: String { QRRenderer.normalised(typed) }

    var body: some View {
        VStack(spacing: 0) {
            // The code as the box shows it stays at the top; only what is under it scrolls (owner, 2026-12-08).
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    headerButton("Cancel") { dismiss() }
                    Spacer()
                    Text("New QR code")
                        .themeText(.row)
                        .foregroundStyle(theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    headerButton("Save") { save(); dismiss() }
                        .disabled(link.isEmpty)
                        .opacity(link.isEmpty ? 0.4 : 1)
                }
                preview
                    .padding(.top, 4)
            }
            .padding(.horizontal, theme.margin)
            .padding(.top, 16)
            ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BoxSection(label: "Link", top: 18) {
                    HStack(spacing: 8) {
                        BoxField(prompt: "Paste or type a link", text: $typed)
                            .keyboardType(.URL)
                        Button {
                            if let pasted = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string {
                                typed = pasted
                            }
                        } label: {
                            Text("Paste")
                                .themeText(.rowValue)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 46 * ui)
                                .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
                        }
                        .buttonStyle(ThemedPressStyle())
                    }
                    Text(status)
                        .themeText(.eyebrow)
                        .foregroundStyle(statusIsWarning ? theme.destructive : theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                BoxSection(label: "Name") {
                    BoxField(prompt: link.isEmpty ? "Optional" : QRRenderer.defaultTitle(link), text: $title)
                }
                QRStyleEditor(style: $style)
                Button {
                    guard let jpeg = QRRenderer.boxJPEG(link, style: style) else { return }
                    save()
                    onShow(jpeg)
                    dismiss()
                } label: {
                    Text("Show on box")
                        .themeText(.button)
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 52 * ui)
                        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
                }
                .buttonStyle(ThemedPressStyle())
                .disabled(link.isEmpty)
                .opacity(link.isEmpty ? 0.4 : 1)
                .padding(.top, 18)
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
            // Tapping off the link field closes the keyboard; buttons and fields in front still take their taps.
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
            )
        }
        .bouncesOnlyWhenNeeded()
        // Typing goes on while scrolling (owner, 2026-12-06); tapping off the field closes the keyboard.
        .scrollDismissesKeyboard(.never)
        }
        .background(theme.background.ignoresSafeArea())
    }

    private var preview: some View {
        ZStack {
            if link.isEmpty {
                // An example code until a link is typed (owner, 2026-12-06): the code as the box shows it
                // (Figma 23 "On the box · QR": black on white, box logo in the middle), full strength, so the
                // style choices below show on a real code from the start. The word sits under it, not on it.
                VStack(spacing: 8) {
                    QRCodeView(link: Self.exampleLink, side: 160, style: style)
                    Text("EXAMPLE")
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.inkFaint)
                }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Example code. Your code shows here once you add a link.")
                    .transition(.opacity)
            } else {
                QRCodeView(link: link, side: 160, style: style)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: link.isEmpty)
    }

    private var status: String {
        guard !link.isEmpty else { return "THE LINK GOES INSIDE THE CODE, SO IT NEVER EXPIRES" }
        guard let px = QRRenderer.boxPixelsPerModule(link) else { return "TOO LONG FOR A QR CODE" }
        if px < 3 { return "\(link.count) CHARACTERS · TOO DENSE TO SCAN ON YOUR BOX, SHORTEN IT" }
        return "\(link.count) CHARACTERS · SCANS WELL ON YOUR BOX"
    }

    private var statusIsWarning: Bool {
        guard !link.isEmpty else { return false }
        return (QRRenderer.boxPixelsPerModule(link) ?? 0) < 3
    }

    private func save() {
        guard !link.isEmpty else { return }
        let name = title.trimmingCharacters(in: .whitespaces)
        QRCodeStore.shared.add(title: name.isEmpty ? QRRenderer.defaultTitle(link) : name, link: link, style: style)
    }

    private func headerButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .themeText(.headerLink)
                .foregroundStyle(theme.headerLink)
                .frame(minWidth: 44 * ui, minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }
}

// MARK: - Saved code (Figma 22)

struct QRDetailSheet: View {
    @Environment(\.uiScale) private var ui
    let entry: QRCodeEntry
    let onShow: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var savedNote: String?
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(backTitle: "QR", title: entry.title) { dismiss() }
                Text(entry.link.uppercased())
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .padding(.top, 4)
                QRCodeView(link: entry.link, side: 240, style: entry.style ?? .classic)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
                    .padding(.top, 18)
                Button {
                    guard let jpeg = QRRenderer.boxJPEG(entry.link, style: entry.style ?? .classic) else { return }
                    onShow(jpeg)
                    dismiss()
                } label: {
                    Text("Show on box")
                        .themeText(.button)
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 52 * ui)
                        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
                }
                .buttonStyle(ThemedPressStyle())
                .padding(.top, 18)
                StatsPanel {
                    BoxButtonRow(row: BoxRow(title: "Save to Photos", value: savedNote, trailing: .none)) { saveToPhotos() }
                    StatsPanelRule()
                    if let share = QRRenderer.image(entry.link, side: 1024, style: entry.style ?? .classic) {
                        ShareLink(item: Image(uiImage: share),
                                  preview: SharePreview(entry.title, image: Image(uiImage: share))) {
                            BoxRow(title: "Share", trailing: .external)
                        }
                        .buttonStyle(ThemedPressStyle())
                        StatsPanelRule()
                    }
                    BoxButtonRow(row: BoxRow(title: "Delete", trailing: .none, titleColor: theme.destructive)) {
                        confirmDelete = true
                    }
                }
                .padding(.top, 10)
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .bouncesOnlyWhenNeeded()
        .background(theme.background.ignoresSafeArea())
        .alert("Delete this code?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                QRCodeStore.shared.remove(entry)
                dismiss()
            }
        } message: {
            Text("It's removed from this list. Copies already saved or shared keep working.")
        }
    }

    /// Adds a 1024 px copy to the photo library (add-only permission, NSPhotoLibraryAddUsageDescription).
    private func saveToPhotos() {
        guard let image = QRRenderer.image(entry.link, side: 1024, style: entry.style ?? .classic) else { return }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        withAnimation(.easeOut(duration: 0.2)) { savedNote = "Saved" }
    }
}

// MARK: - Style editor

/// Colours for a new code: Classic / Inverted presets, then square swatches for the code, the background
/// and the inside of the box mark. Warns when the contrast is too low to scan.
struct QRStyleEditor: View {
    @Environment(\.uiScale) private var ui
    @Binding var style: QRStyle
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let palette: [(String, UInt32)] = [
        ("Black", 0x000000), ("White", 0xFFFFFF), ("Blue", 0x0A84FF), ("Green", 0x34C759),
        ("Red", 0xFF3B30), ("Orange", 0xFF9F0A), ("Pink", 0xFF375F), ("Purple", 0xBF5AF2),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoxSection(label: "Style") {
                // One "Invert" (owner, 2026-12-06: "cant we have one button"): it swaps the code and background
                // colours, so on Classic it gives white on black and tapping again goes back. Lit while inverted.
                HStack(spacing: 8) {
                    preset("Classic", selected: style == .classic) { style = .classic }
                    preset("Invert", selected: style.isInverted) { style = style.swapped }
                }
            }
            row("Code", value: style.dark) { style.dark = $0 }
            row("Background", value: style.light) { style.light = $0 }
            row("Inside the box", value: style.markInside ?? style.light, none: style.markInside == nil) {
                style.markInside = $0 == style.light ? nil : $0
            }
            if style.lowContrast {
                Text("LOW CONTRAST \u{00B7} PHONES MAY NOT SCAN IT")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.destructive)
                    .padding(.top, 8)
            } else if style.isInverted {
                Text("INVERTED \u{00B7} THE IPHONE CAMERA READS IT, SOME OLDER APPS DON'T")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    .padding(.top, 8)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: style)
    }

    private func preset(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(selected ? theme.ink : theme.inkSoft)
                .frame(maxWidth: .infinity, minHeight: 40 * ui)
                .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                    .fill(selected ? theme.rule : theme.artSurface))
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ label: String, value: UInt32, none: Bool = false, set: @escaping (UInt32) -> Void) -> some View {
        BoxSection(label: label, top: 14) {
            // Only colours the box shows exactly (`ScreenPalette`, owner 2026-12-06).
            ScreenColourGrid(label: label, selected: none ? style.light : value, onPick: set)
        }
    }
}
