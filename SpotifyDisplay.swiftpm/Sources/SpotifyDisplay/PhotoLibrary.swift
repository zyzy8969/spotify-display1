import SwiftUI
import PhotosUI
import UIKit
import CryptoKit
import ImageIO

/// Photos the person has shown on the keychain, saved on the phone so they can be shown again from the
/// Photos page. Each is kept as the exact square JPEG that was sent: the board saves a photo on its card
/// under the hash of those bytes (BLE_PROTOCOL 1.18), so showing a saved one again is a cache hit drawn
/// from the card in about a second. Newest first, at most `cap`. Removing one only removes it here.
@MainActor
final class PhotoLibrary: ObservableObject {
    static let shared = PhotoLibrary()
    static let cap = 60

    struct Item: Codable, Identifiable, Equatable {
        /// MD5 of the JPEG bytes (hex), also the file name.
        let id: String
        var added: Date
        /// Starred: one of these is shown when the keychain connects with nothing playing (the
        /// "Start-up picture" setting). Optional so an index.json saved before stars still decodes.
        var favorite: Bool? = nil

        /// True for a photo added in bulk and never shown, so not on the keychain's card yet. Nil
        /// (also every photo saved before this field) = shown at least once, on the card.
        var notOnBoard: Bool? = nil

        var isFavorite: Bool { favorite ?? false }
        var isOnBoard: Bool { notOnBoard != true }
    }

    @Published private(set) var items: [Item] = []

    /// The starred photos, newest first. Only ones on the card count (a star needs a show first).
    var favorites: [Item] { items.filter { $0.isFavorite && $0.isOnBoard } }

    private let directory: URL? = {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("PhotoLibrary.v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var indexURL: URL? { directory?.appendingPathComponent("index.json") }

    private init() {
        if let url = indexURL, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved.filter { fileURL(for: $0.id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        }
    }

    func fileURL(for id: String) -> URL? {
        directory?.appendingPathComponent(id + ".jpg")
    }

    /// Saves `jpeg` (or moves it to the front if it is already saved). `onBoard`: it is being shown
    /// on the keychain now (so it lands on the card); false for a bulk add that sends nothing.
    func add(_ jpeg: Data, onBoard: Bool = true) {
        let id = jpeg.md5Hex
        if !items.contains(where: { $0.id == id }) {
            guard let url = fileURL(for: id) else { return }
            try? jpeg.write(to: url, options: .atomic)
        }
        items = Self.inserting(id: id, onBoard: onBoard, into: items, now: Date())
        let (kept, dropped) = Self.trimmed(items, cap: Self.cap)
        items = kept
        for gone in dropped {
            if let url = fileURL(for: gone.id) { try? FileManager.default.removeItem(at: url) }
        }
        saveIndex()
    }

    /// Over `cap`: drops the oldest unstarred photos first; starred ones only once nothing else is left.
    nonisolated static func trimmed(_ items: [Item], cap: Int) -> (kept: [Item], dropped: [Item]) {
        var kept = items
        var dropped: [Item] = []
        while kept.count > cap {
            let i = kept.lastIndex(where: { !$0.isFavorite }) ?? kept.count - 1
            dropped.append(kept.remove(at: i))
        }
        return (kept, dropped)
    }

    /// `items` with `id` at the front. A photo once shown stays on the board; a bulk re-add never
    /// marks a shown photo as not on the board.
    nonisolated static func inserting(id: String, onBoard: Bool, into items: [Item], now: Date) -> [Item] {
        var items = items
        var item: Item
        if let i = items.firstIndex(where: { $0.id == id }) {
            item = items.remove(at: i)
            item.added = now
            if onBoard { item.notOnBoard = nil }
        } else {
            item = Item(id: id, added: now, notOnBoard: onBoard ? nil : true)
        }
        items.insert(item, at: 0)
        return items
    }

    /// Only a photo already on the keychain's card can be starred.
    func toggleFavorite(_ item: Item) {
        guard let i = items.firstIndex(where: { $0.id == item.id }), items[i].isOnBoard else { return }
        items[i].favorite = items[i].isFavorite ? nil : true
        saveIndex()
    }

    // MARK: Start-up picture

    /// UserDefaults key of the "Start-up picture" setting (Settings, Keychain section).
    nonisolated static let startupPictureKey = "startupPicture"
    /// The starred photo shown at the last connect, so the next connect picks a different one.
    private static let lastStartupKey = "startupPicture.lastId"

    /// A random starred photo's JPEG for the start-up picture, never the one shown last time when
    /// there are two or more. Nil with no stars.
    func nextStartupJPEG() -> Data? {
        var candidates = favorites.map(\.id)
        let defaults = UserDefaults.standard
        var rng = SystemRandomNumberGenerator()
        while let id = Self.pickStartup(from: candidates, last: defaults.string(forKey: Self.lastStartupKey), using: &rng) {
            if let url = fileURL(for: id), let jpeg = try? Data(contentsOf: url) {
                defaults.set(id, forKey: Self.lastStartupKey)
                return jpeg
            }
            candidates.removeAll { $0 == id }  // file missing: try another
        }
        return nil
    }

    /// Random pick from `ids`, skipping `last` unless it is the only one.
    nonisolated static func pickStartup<R: RandomNumberGenerator>(from ids: [String], last: String?,
                                                                   using rng: inout R) -> String? {
        let others = ids.filter { $0 != last }
        return (others.isEmpty ? ids : others).randomElement(using: &rng)
    }

    /// The saved JPEG, unchanged.
    func jpeg(for item: Item) -> Data? {
        fileURL(for: item.id).flatMap { try? Data(contentsOf: $0) }
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        if let url = fileURL(for: item.id) { try? FileManager.default.removeItem(at: url) }
        saveIndex()
    }

    private func saveIndex() {
        guard let url = indexURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

private extension Data {
    /// File name for a saved photo (not a security use).
    var md5Hex: String {
        Insecure.MD5.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}

/// The Photos page (header photo icon): add a photo from the phone, or pick one already shown before.
struct PhotoLibraryView: View {
    @Environment(\.uiScale) private var ui
    /// A new photo picked from the phone's library.
    let onPicked: (PhotosPickerItem) -> Void
    /// A saved photo chosen (its exact JPEG).
    let onChoose: (Data) -> Void
    /// A GIF chosen on the GIFs tab (BLE_PROTOCOL 1.25): from GIPHY, or made from a video.
    let onGIF: (GifChoice) -> Void

    private enum Tab: Hashable { case photos, gifs, qr, text }
    @State private var tab = Tab.photos

    @ObservedObject private var library = PhotoLibrary.shared
    @Environment(\.dismiss) private var sheetDismiss
    @Environment(\.tabPage) private var tabPage
    /// Back to Now when shown as a tab; otherwise closes the sheet.
    private func dismiss() { if let tabPage { tabPage() } else { sheetDismiss() } }
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pickedItems: [PhotosPickerItem] = []
    /// Photos still being read and saved after a multi-pick (shown under the add button).
    @State private var adding = 0
    @State private var addFailed = 0
    /// Select mode on the saved grid: tap photos to pick them, then delete them together.
    @State private var selecting = false
    @State private var selected = Set<PhotoLibrary.Item.ID>()
    @State private var confirmDelete = false

    // Three across on phones; more on wider screens, so big screens scroll less (owner, 2026-12-06).
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]

    var body: some View {
        // The header and the four tabs never move (owner, 2026-12-08: switching tabs should be seamless, like the
        // Settings and Live transitions); only what is under them crossfades.
        VStack(alignment: .leading, spacing: 18) {
            libraryHeader
                .padding(.horizontal, theme.margin + 4)
            ZStack(alignment: .top) {
                if tab == .text { textPage.transition(.opacity) } else { scrollPage.transition(.opacity) }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: tab)
        // Scrolling keeps the keyboard up so typing goes on (owner, 2026-12-06); tapping off the field closes it
        // (the Text page's background tap).
        .scrollDismissesKeyboard(.never)
        .background(theme.background.ignoresSafeArea())
        .alert("Delete \(selected.count) photo\(selected.count == 1 ? "" : "s")?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                for item in library.items where selected.contains(item.id) { library.remove(item) }
                selected.removeAll()
                selecting = false
            }
        } message: {
            Text("They're removed from this list on your phone. Your Photos app keeps the originals.")
        }
        .onChange(of: tab) { _ in
            selecting = false
            selected.removeAll()
        }
    }

    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetHeader(title: tabPage != nil ? "Library" : (tab == .photos ? "Photos" : tab == .gifs ? "GIFs" : tab == .qr ? "QR codes" : "Text")) { dismiss() }
            BoxSegmented(selection: $tab, options: [(Tab.photos, "Photos"), (Tab.gifs, "GIFs"), (Tab.qr, "QR"), (Tab.text, "Text")])
        }
    }

    /// The Text tab: the header stays, and the page below it keeps the box's picture pinned at the top while
    /// everything else scrolls (owner, 2026-12-08: always see what the box looks like).
    private var textPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            // A message is drawn here as a 240x240 picture and shown like a photo: no BLE change.
            TextPageContent { jpeg in
                onChoose(jpeg)
                dismiss()
            }
        }
        .padding(.horizontal, theme.margin + 4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var scrollPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if tab == .gifs {
                    GifPageContent(onSend: onGIF) { dismiss() }
                } else if tab == .qr {
                    // A code is shown like a photo: the same send path, no BLE change.
                    QRPageContent { jpeg in
                        onChoose(jpeg)
                        dismiss()
                    }
                } else {
                // Several at once go straight into Saved; a single pick is shown on the keychain.
                // `.current`: the photo as stored (often HEIC), not transcoded to JPEG first, which was
                // the slow part of loading one; ImageIO reads HEIC directly.
                PhotosPicker(selection: $pickedItems, maxSelectionCount: 30, selectionBehavior: .ordered,
                             matching: .images, preferredItemEncoding: .current) {
                    HStack(spacing: 10) {
                        Text("+  Add from your photos")
                            .themeText(.row)
                            .foregroundStyle(theme.ink)
                        Spacer(minLength: 8)
                        Text("One or more")
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.inkFaint)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12 * ui, weight: .semibold))
                            .foregroundStyle(theme.inkFaint)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: 54 * ui)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Add photos from your photo library")
                .accessibilityHint("Pick one to show it on the display, or several to save them all here")
                .onChange(of: pickedItems) { items in
                    guard !items.isEmpty else { return }
                    pickedItems = []
                    if items.count == 1 {
                        onPicked(items[0])
                        dismiss()
                    } else {
                        addAll(items)
                    }
                }

                if adding > 0 || addFailed > 0 {
                    HStack(spacing: 8) {
                        if adding > 0 { ProgressView().controlSize(.small) }
                        Text(addingStatus)
                            .themeText(.footnote)
                            .foregroundStyle(theme.inkSoft)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(selecting ? "\(selected.count) selected"
                             : library.items.isEmpty ? "Saved" : "Saved \u{00B7} \(library.items.count)")
                        Spacer(minLength: 8)
                        if !library.items.isEmpty {
                            Button {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    selecting.toggle()
                                    selected.removeAll()
                                }
                            } label: {
                                Text(selecting ? "Done" : "Select")
                                    .foregroundStyle(theme.ink)
                                    .frame(minWidth: 44 * ui, minHeight: 32 * ui, alignment: .trailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(selecting ? "Leaves select mode" : "Pick photos to delete")
                        }
                    }
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    if selecting {
                        Button {
                            confirmDelete = true
                        } label: {
                            Text(selected.isEmpty ? "Delete" : "Delete \(selected.count)")
                                .themeText(.button)
                                .foregroundStyle(Color.white)
                                .frame(maxWidth: .infinity, minHeight: 48 * ui)
                                .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.destructive))
                        }
                        .buttonStyle(ThemedPressStyle())
                        .disabled(selected.isEmpty)
                        .opacity(selected.isEmpty ? 0.4 : 1)
                        .padding(.vertical, 6)
                        .transition(.opacity)
                    }
                    BoxFootnote(text: library.items.isEmpty
                         ? "Photos you show on your box are saved here, so you can show them again."
                         : "Tap one to show it again. Touch and hold to star it for start-up or remove it. Grey ones haven't been on your box yet.")
                }

                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(library.items) { item in
                        Button {
                            if selecting {
                                if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                                return
                            }
                            guard let jpeg = library.jpeg(for: item) else { return }
                            onChoose(jpeg)
                            dismiss()
                        } label: {
                            PhotoThumb(item: item)
                                .overlay { if selecting { SelectMark(on: selected.contains(item.id)) } }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if item.isOnBoard {
                                Button {
                                    library.toggleFavorite(item)
                                } label: {
                                    Label(item.isFavorite ? "Unstar" : "Star for start-up",
                                          systemImage: item.isFavorite ? "star.slash" : "star")
                                }
                            } else {
                                Button {} label: {
                                    Label("Show it once to star it", systemImage: "star")
                                }
                                .disabled(true)
                            }
                            Button(role: .destructive) {
                                library.remove(item)
                            } label: {
                                Label("Remove from saved", systemImage: "trash")
                            }
                        }
                        .accessibilityLabel("\(item.isFavorite ? "Starred photo" : item.isOnBoard ? "Saved photo" : "Saved photo, not on the keychain yet") from \(item.added.formatted(date: .abbreviated, time: .shortened))")
                        .accessibilityHint("Shows it on the display")
                    }
                }
                }  // photos tab
            }
            .padding(.horizontal, theme.margin + 4)
            .padding(.bottom, 32)
        }
    }

    private var addingStatus: String {
        var parts: [String] = []
        if adding > 0 { parts.append("Adding \(adding) photo\(adding == 1 ? "" : "s")\u{2026}") }
        if addFailed > 0 { parts.append("\(addFailed) couldn\u{2019}t be read.") }
        return parts.joined(separator: " ")
    }

    /// Reads and squares every picked photo in parallel (off the main thread), then saves them in the
    /// order picked: the first one picked ends up at the top. Nothing is sent to the keychain.
    private func addAll(_ items: [PhotosPickerItem]) {
        adding += items.count
        addFailed = 0
        Task {
            var jpegs = [Data?](repeating: nil, count: items.count)
            await withTaskGroup(of: (Int, Data?).self) { group in
                for (i, item) in items.enumerated() {
                    group.addTask {
                        guard let data = try? await item.loadTransferable(type: Data.self) else { return (i, nil) }
                        return (i, PhotoPrep.squareJPEG(fromPhotoData: data))
                    }
                }
                for await (i, jpeg) in group {
                    jpegs[i] = jpeg
                }
            }
            adding = max(0, adding - items.count)
            // `add` puts each at the front, so add the last-picked first.
            for jpeg in jpegs.reversed() {
                if let jpeg { library.add(jpeg, onBoard: false) } else { addFailed += 1 }
            }
        }
    }
}

/// A saved photo's square thumbnail, decoded off the main thread.
private struct PhotoThumb: View {
    @Environment(\.uiScale) private var ui
    let item: PhotoLibrary.Item
    @State private var image: UIImage?
    @Environment(\.theme) private var theme

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    theme.artSurface
                }
            }
            .overlay {
                // Added in bulk and never shown: not on the keychain's card yet.
                if !item.isOnBoard { Color.gray.opacity(0.55) }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
            .overlay(alignment: .topTrailing) {
                if item.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10 * ui, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 20 * ui, height: 20 * ui)
                        .background(RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.72)))
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .task(id: item.id) {
                guard image == nil else { return }
                let key = item.id as NSString
                if let cached = Self.cache.object(forKey: key) {
                    image = cached
                    return
                }
                // File read and decode both off the main thread (the read used to run on it).
                guard let url = PhotoLibrary.shared.fileURL(for: item.id) else { return }
                let thumb = await Task.detached(priority: .userInitiated) {
                    PhotoThumb.thumbnail(at: url)
                }.value
                if let thumb { Self.cache.setObject(thumb, forKey: key) }
                image = thumb
            }
    }

    /// Decoded thumbnails, so reopening the Photos page shows them at once.
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = PhotoLibrary.cap
        return c
    }()

    /// ImageIO straight to a small image, without decoding the full 480x480 JPEG first.
    nonisolated static func thumbnail(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
    }
}
