import SwiftUI
import PhotosUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// The GIFs tab of the Library page, laid out like the Photos tab (owner, 2026-12-05): "Make one from a video"
/// with the app's own trimmer (`GifTrimmerView`, up to 15 s) and "Search GIPHY" at the top, then the saved
/// GIFs in a three-column grid with Select (star one for the start-up picture). Search opens in place of the
/// grid. Whatever you tap is shown on the keychain (BLE_PROTOCOL 1.25) and on the app's cover.
@MainActor
struct GifPageContent: View {
    @Environment(\.uiScale) private var ui
    let onSend: (GifChoice) -> Void
    let close: () -> Void

    @ObservedObject private var search = GifSearchModel.shared
    @ObservedObject private var library = GifLibrary.shared
    /// Only read, so the tab updates when a development key is set in Settings > Advanced.
    @AppStorage(GiphyClient.keyDefaultsKey) private var giphyKey = ""
    @Environment(\.theme) private var theme

    // Video -> GIF.
    @State private var pickedVideo: PhotosPickerItem?
    /// The picked video (a temporary copy) open in the trimmer. Its file is deleted when the trimmer closes.
    @State private var trimming: TrimRequest?
    @State private var loadingVideo = false
    /// 0...1 while frames are read; nil when not converting.
    @State private var videoProgress: Double?
    @State private var videoError: String?
    @State private var videoTask: Task<Void, Never>?

    // Three across on phones; more on wider screens, so big screens scroll less (owner, 2026-12-06).
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]
    /// Select mode on the saved grid: tap GIFs to pick them, then delete them together.
    @State private var selecting = false
    @State private var selected = Set<GifLibrary.Item.ID>()
    @State private var confirmDelete = false
    /// GIPHY search is open in place of the saved grid (its row at the top opens it, Cancel closes it).
    @State private var showingSearch = false
    @FocusState private var searchFocused: Bool

    /// Laid out like the Photos tab (owner, 2026-12-05): add rows at the top (from a video, or GIPHY search),
    /// then the saved GIFs in the same three-column grid, with Select.
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            videoRow
            if GiphyClient.apiKey != nil && !showingSearch {
                searchRow
            }
            if showingSearch {
                searchSection
                    .transition(.opacity)
            } else {
                savedSection
                    .transition(.opacity)
            }
            if GiphyClient.apiKey == nil {
                keyEntry
            }
        }
        .animation(.easeOut(duration: 0.2), value: showingSearch)
        .task { await search.loadIfNeeded() }
        .onChange(of: pickedVideo) { item in
            guard let item else { return }
            pickedVideo = nil
            openVideo(item)
        }
        .sheet(item: $trimming, onDismiss: {
            // Closed (Cancel, swipe, or the GIF made): stop any conversion and drop the copy.
            videoTask?.cancel()
            videoProgress = nil
        }) { request in
            GifTrimmerView(url: request.url, progress: videoProgress, error: videoError) {
                trimming = nil
            } onMake: { start, length in
                makeGIF(request, start: start, length: length)
            }
            .environment(\.theme, theme)
            .preferredColorScheme(theme.colorScheme)
            .onDisappear { try? FileManager.default.removeItem(at: request.url) }
        }
        .onDisappear {
            // Closing the page abandons a conversion: nothing is sent later on its own.
            videoTask?.cancel()
        }
    }

    // MARK: Add rows

    /// The same panel row as Photos' "+ Add from your photos".
    private func addRow(_ title: String, detail: String, busy: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .themeText(.row)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Text(detail)
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12 * ui, weight: .semibold))
                .foregroundStyle(theme.inkFaint)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 54 * ui)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .contentShape(Rectangle())
    }

    private var videoRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Videos and GIFs saved in Photos (owner, 2026-12-08: camera-roll GIFs never reached the box as GIFs).
            PhotosPicker(selection: $pickedVideo, matching: .any(of: [.videos, .images]), preferredItemEncoding: .current) {
                addRow("+  From a video or GIF",
                       detail: "Up to \(Int(AnimationPrep.videoMaxSeconds)) s",
                       busy: loadingVideo)
            }
            .buttonStyle(.plain)
            .disabled(loadingVideo || videoProgress != nil)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Make a GIF from a video or a GIF in your photos, up to \(Int(AnimationPrep.videoMaxSeconds)) seconds")
            .accessibilityHint("Pick a video and choose the part you want, or pick a GIF, and show it on the display")
            if let videoError, trimming == nil {
                Text(videoError)
                    .themeText(.footnote)
                    .foregroundStyle(theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var searchRow: some View {
        Button {
            showingSearch = true
            searchFocused = true
        } label: {
            addRow("\u{2315}  Search GIPHY", detail: "Trending")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search GIPHY")
        .accessibilityHint("Find a GIF to show on the display")
    }

    // MARK: Saved

    /// Saved GIFs (made from your videos, and GIPHY ones you showed or starred), newest first: the Photos tab's
    /// "Saved · N" line with Select, then the grid.
    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(selecting ? "\(selected.count) selected"
                     : library.items.isEmpty ? "Saved" : "Saved \u{00B7} \(library.items.count)")
                    .accessibilityAddTraits(.isHeader)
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
                    .accessibilityHint(selecting ? "Leaves select mode" : "Pick GIFs to delete")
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
                 ? "GIFs you show on your box are saved here, so you can show them again."
                 : "Tap one to show it again. Touch and hold to star it for start-up or remove it.")
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(library.items) { item in
                    Button {
                        if selecting {
                            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                        } else {
                            send(.saved(item))
                        }
                    } label: {
                        RecentGifTile(item: item)
                            .overlay { if selecting { SelectMark(on: selected.contains(item.id)) } }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            library.toggleFavorite(item)
                        } label: {
                            Label(item.isFavorite ? "Unstar" : "Star for start-up",
                                  systemImage: item.isFavorite ? "star.slash" : "star")
                        }
                        Button(role: .destructive) {
                            library.remove(item)
                        } label: {
                            Label("Remove from saved", systemImage: "trash")
                        }
                    }
                    .accessibilityLabel((item.giphy.map { $0.title.isEmpty ? "GIF" : $0.title } ?? "Your GIF")
                                        + (item.isFavorite ? ", starred" : ""))
                    .accessibilityHint(selecting ? "Selects it" : "Shows it on the display. Touch and hold to star or remove it.")
                }
            }
            .padding(.top, 10)
        }
        .alert("Delete \(selected.count) GIF\(selected.count == 1 ? "" : "s")?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                for item in library.items where selected.contains(item.id) { library.remove(item) }
                selected.removeAll()
                selecting = false
            }
        } message: {
            Text("They're removed from this phone. A GIF already saved on your box stays there until you clear its covers.")
        }
    }

    // MARK: Search section

    /// The search field with Cancel (back to the saved grid), then trending or search results.
    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                searchField
                Button("Cancel") {
                    searchFocused = false
                    search.clearSearch()
                    showingSearch = false
                }
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .frame(minHeight: 44 * ui)
            }
            if let error = search.error {
                Text(error)
                    .themeText(.footnote)
                    .foregroundStyle(theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            results
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14 * ui, weight: .semibold))
                .foregroundStyle(theme.inkSoft)
                .padding(.leading, 12)
                .accessibilityHidden(true)
            TextField("", text: $search.query, prompt: Text("Search GIPHY").foregroundColor(theme.inkFaint))
                .themeText(.row)
                .foregroundStyle(theme.ink)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .onSubmit { Task { await search.load(reset: true) } }
                .accessibilityLabel("Search GIPHY")
            if !search.query.isEmpty || search.shownQuery?.isEmpty == false {
                Button {
                    search.clearSearch()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13 * ui, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .frame(width: 44 * ui, height: 44 * ui)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityHint("Shows recommended GIFs again")
            }
        }
        .frame(minHeight: 44 * ui)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    /// Trending or search results in a tight 3-column grid, then "More" and GIPHY's attribution.
    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            if search.shownQuery == "" && !search.results.isEmpty {
                Text(search.recommending ? "Recommended for you" : "Trending")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    .accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(search.results) { gif in
                    Button {
                        send(.giphy(gif))
                    } label: {
                        GifThumb(url: gif.previewURL)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            library.addGiphy(gif, favorite: true)
                        } label: {
                            Label("Star for start-up", systemImage: "star")
                        }
                    }
                    .accessibilityLabel(gif.title.isEmpty ? "GIF" : gif.title)
                    .accessibilityHint("Shows it on the display until you tap the cover. Touch and hold to star it.")
                }
            }
            if search.searching {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44 * ui)
            } else if search.canLoadMore {
                Button {
                    Task { await search.load(reset: false) }
                } label: {
                    Text("More")
                        .themeText(.rowValue)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 44 * ui)
                        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Loads more GIFs")
            }

            // GIPHY's terms: "Powered By GIPHY" wherever its results are shown.
            Text("Powered by GIPHY")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
        }
    }

    /// No key in this build. Customers never handle keys: the cloud build puts the app's own key in
    /// (GitHub secret `GIPHY_API_KEY`); the Settings override is only for development.
    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("GIF search")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .accessibilityAddTraits(.isHeader)
            Text("GIF search isn\u{2019}t set up in this version of the app. You can still make a GIF from one of your videos.")
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func send(_ choice: GifChoice) {
        onSend(choice)
        close()
    }

    /// Copies the picked video, then opens the trimmer on it.
    private func openVideo(_ item: PhotosPickerItem) {
        videoTask?.cancel()
        videoError = nil
        loadingVideo = true
        videoTask = Task {
            // A cancelled pick must not stop the spinner of the pick that replaced it.
            defer { if !Task.isCancelled { loadingVideo = false } }
            // A GIF from the camera roll: shown as it is (no trimmer), and kept on the box like a video GIF.
            if item.supportedContentTypes.contains(where: { $0.identifier == "com.compuserve.gif" })
                || !item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled else {
                    if !Task.isCancelled { videoError = "Could not read that GIF." }
                    return
                }
                guard AnimationPrep.isAnimatedGIF(data) else {
                    videoError = "That is a still picture. Pick a video or a moving GIF (photos go on the Photos tab)."
                    return
                }
                let made = await Task.detached(priority: .userInitiated) { AnimationPrep.fromOwnGIF(data) }.value
                guard !Task.isCancelled else { return }
                guard let made else {
                    videoError = "Could not read that GIF."
                    return
                }
                send(.video(made))
                return
            }
            var movie: PickedMovie?
            var reason: String?
            do {
                movie = try await item.loadTransferable(type: PickedMovie.self)
            } catch {
                reason = error.localizedDescription
            }
            // No file: try the bytes (some videos only come that way).
            if movie == nil, !Task.isCancelled, let data = try? await item.loadTransferable(type: Data.self) {
                movie = PickedMovie.fromData(data)
            }
            guard let movie else {
                if !Task.isCancelled {
                    videoError = "Could not read that video." + (reason.map { " (\($0))" } ?? "")
                }
                return
            }
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: movie.url)
                return
            }
            trimming = TrimRequest(url: movie.url)
        }
    }

    /// Reads the part picked in the trimmer and shows it. The trimmer stays open with its progress bar
    /// until the GIF is ready; closing it cancels the conversion (and deletes the video copy).
    private func makeGIF(_ request: TrimRequest, start: Double, length: Double) {
        videoTask?.cancel()
        videoError = nil
        videoProgress = 0
        videoTask = Task {
            let made = await AnimationPrep.fromVideo(url: request.url, start: start, length: length) { p in
                Task { @MainActor in
                    if videoProgress != nil { videoProgress = p }
                }
            }
            guard !Task.isCancelled, trimming?.id == request.id else { return }
            videoProgress = nil
            guard let made else {
                videoError = "Could not make a GIF from that video."
                return
            }
            trimming = nil
            send(.video(made))
        }
    }
}

/// A video waiting in the trimmer.
struct TrimRequest: Identifiable {
    let id = UUID()
    let url: URL
}

/// A recent GIF's square (Figma): it plays (GIPHY) or shows its first frame (made from a video), with a
/// small "GIF" tag and a star on starred ones.
private struct RecentGifTile: View {
    @Environment(\.uiScale) private var ui
    let item: GifLibrary.Item
    @Environment(\.theme) private var theme
    /// How long one loop plays, once known (owner, 2026-12-04: "show the time in the top right corner
    /// like how it says gif on the bottom left").
    @State private var seconds: Double?

    var body: some View {
        Group {
            if let giphy = item.giphy {
                GifThumb(url: giphy.previewURL)
            } else {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let url = GifLibrary.shared.posterURL(for: item.id),
                           let image = UIImage(contentsOfFile: url.path) {
                            Image(uiImage: image).resizable()
                        } else {
                            theme.artSurface
                        }
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
        // Only its length, bottom left (owner, 2026-12-05: "it doesn't need to say gif").
        .overlay(alignment: .bottomLeading) {
            if let seconds {
                TileTag(text: GifDuration.label(seconds))
            }
        }
        .overlay(alignment: .topLeading) {
            if item.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10 * ui, weight: .bold))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .padding(6)
                    .accessibilityHidden(true)
            }
        }
        .task(id: item.id) { seconds = await GifDuration.seconds(for: item) }
    }
}

/// The small black tag on a recent GIF's corner ("GIF", its length).
private struct TileTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.custom(BrandFonts.mono, size: 9).weight(.semibold))
            .tracking(0.5)
            .monospacedDigit()
            .foregroundStyle(Color.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Rectangle().fill(Color.black.opacity(0.6)))
            .padding(4)
            .accessibilityHidden(true)
    }
}

/// How long a recent GIF's loop is. A video GIF: its saved delays (the first `2 * count` bytes of its
/// frames or delta file). A GIPHY GIF: the delays of its grid preview (same timing as the GIF sent, and
/// usually already in the URL cache from the thumbnail). Remembered for the app run.
enum GifDuration {
    @MainActor private static var known: [String: Double] = [:]

    static func label(_ seconds: Double) -> String {
        seconds < 10 ? String(format: "%.1fs", seconds) : "\(Int(seconds.rounded()))s"
    }

    @MainActor
    static func seconds(for item: GifLibrary.Item) async -> Double? {
        if let s = known[item.id] { return s }
        let urls = [GifLibrary.shared.deltaURL(for: item.id), GifLibrary.shared.framesURL(for: item.id)]
        let giphyURL = item.giphy?.previewURL
        let count = item.frameCount
        let s: Double? = await Task.detached(priority: .utility) { () -> Double? in
            if let giphyURL {
                guard let fetched = try? await URLSession.shared.data(from: giphyURL) else { return nil }
                return gifSeconds(fetched.0)
            }
            guard let count, count > 0 else { return nil }
            for case let url? in urls {
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                guard let head = try? handle.read(upToCount: count * 2), head.count == count * 2 else { continue }
                let b = [UInt8](head)
                let ms = (0..<count).reduce(0) { sum, i in
                    sum + max(KeychainAnimation.minDelayMs, Int(b[i * 2]) | Int(b[i * 2 + 1]) << 8)
                }
                return Double(ms) / 1000
            }
            return nil
        }.value
        if let s { known[item.id] = s }
        return s
    }

    /// A GIF file's loop length; 0-10 ms delays count as 100 ms, as browsers (and `AnimationPrep`) do.
    private static func gifSeconds(_ data: Data) -> Double? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let n = CGImageSourceGetCount(src)
        guard n > 0 else { return nil }
        var ms = 0
        for i in 0..<n {
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [String: Any]
            let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let s = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double) ?? 0.1
            let d = Int((s * 1000).rounded())
            ms += d <= 10 ? 100 : d
        }
        return Double(ms) / 1000
    }
}

/// The select-mode mark on a tile: a square check, filled blue when picked, a dim veil over unpicked tiles.
struct SelectMark: View {
    @Environment(\.uiScale) private var ui
    let on: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(on ? 0 : 0.25)
            RoundedRectangle(cornerRadius: 2)
                .fill(on ? theme.display : Color.black.opacity(0.35))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5))
                .overlay {
                    if on {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11 * ui, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                .frame(width: 20 * ui, height: 20 * ui)
                .padding(5)
        }
        .accessibilityHidden(true)
    }
}
