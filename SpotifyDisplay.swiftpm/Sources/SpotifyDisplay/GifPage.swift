import SwiftUI
import PhotosUI
import UIKit
import ImageIO

/// The GIFs tab of the Library page (Figma "Library · GIFs"): "Make a GIF from a video" with the app's own
/// trimmer (`GifTrimmerView`, up to 15 s), GIFs you showed lately (star the ones you like: a starred GIF can
/// be the start-up picture), and a GIPHY search. Whatever you tap is shown on the keychain (BLE_PROTOCOL
/// 1.25) and on the app's cover.
@MainActor
struct GifPageContent: View {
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

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)
    /// Select mode on the Recent row: tap GIFs to pick them, then delete them together.
    @State private var selecting = false
    @State private var selected = Set<GifLibrary.Item.ID>()
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            videoRow

            if !library.items.isEmpty { recentRow }

            if GiphyClient.apiKey == nil {
                keyEntry
            } else {
                searchField
                if let error = search.error {
                    Text(error)
                        .themeText(.footnote)
                        .foregroundStyle(theme.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
                results
            }
        }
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

    // MARK: Video row

    /// Figma: one flat panel row with a video icon, title, "Up to 15 s · can be saved on your box", chevron.
    private var videoRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhotosPicker(selection: $pickedVideo, matching: .videos, preferredItemEncoding: .current) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(theme.background)
                        if loadingVideo {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "video.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.ink)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Make a GIF from a video")
                            .themeText(.row)
                            .foregroundStyle(theme.ink)
                        Text("Up to \(Int(AnimationPrep.videoMaxSeconds)) s \u{00B7} can be saved on your box")
                            .themeText(.footnote)
                            .foregroundStyle(theme.inkSoft)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loadingVideo || videoProgress != nil)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Make a GIF from a video, up to \(Int(AnimationPrep.videoMaxSeconds)) seconds")
            .accessibilityHint("Pick a video, choose the part you want, and show it on the display")
            if let videoError, trimming == nil {
                Text(videoError)
                    .themeText(.footnote)
                    .foregroundStyle(theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Recent and favourites

    /// GIFs shown lately, starred ones marked. One row that scrolls sideways, so search results stay high.
    private var recentRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selecting ? "\(selected.count) selected" : "Recent \u{00B7} hold to star")
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if !selecting {
                    Text("\(library.items.count)")
                        .accessibilityLabel("\(library.items.count) GIFs, \(library.favorites.count) starred")
                }
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        selecting.toggle()
                        selected.removeAll()
                    }
                } label: {
                    Text(selecting ? "Done" : "Select")
                        .foregroundStyle(theme.ink)
                        .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(selecting ? "Leaves select mode" : "Pick GIFs to delete")
            }
            .themeText(.eyebrow)
            .foregroundStyle(theme.inkFaint)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(library.items) { item in
                        Button {
                            if selecting {
                                if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                            } else {
                                send(.saved(item))
                            }
                        } label: {
                            RecentGifTile(item: item)
                                .frame(width: 108, height: 108)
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
                                Label("Remove", systemImage: "trash")
                            }
                        }
                        .accessibilityLabel((item.giphy.map { $0.title.isEmpty ? "GIF" : $0.title } ?? "Your GIF")
                                            + (item.isFavorite ? ", starred" : ""))
                        .accessibilityHint("Shows it on the display. Touch and hold to star or remove it.")
                    }
                }
            }
            if selecting {
                Button {
                    confirmDelete = true
                } label: {
                    Text(selected.isEmpty ? "Delete" : "Delete \(selected.count)")
                        .themeText(.button)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.destructive))
                }
                .buttonStyle(ThemedPressStyle())
                .disabled(selected.isEmpty)
                .opacity(selected.isEmpty ? 0.4 : 1)
                .transition(.opacity)
            }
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

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.inkSoft)
                .padding(.leading, 12)
                .accessibilityHidden(true)
            TextField("", text: $search.query, prompt: Text("Search GIPHY").foregroundColor(theme.inkFaint))
                .themeText(.row)
                .foregroundStyle(theme.ink)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { Task { await search.load(reset: true) } }
                .accessibilityLabel("Search GIPHY")
            if !search.query.isEmpty || search.shownQuery?.isEmpty == false {
                Button {
                    search.clearSearch()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.inkFaint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityHint("Shows recommended GIFs again")
            }
        }
        .frame(minHeight: 44)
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
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else if search.canLoadMore {
                Button {
                    Task { await search.load(reset: false) }
                } label: {
                    Text("More")
                        .themeText(.rowValue)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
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
            guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
                if !Task.isCancelled { videoError = "Could not read that video." }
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
        .overlay(alignment: .bottomLeading) {
            TileTag(text: "GIF")
        }
        .overlay(alignment: .topTrailing) {
            if let seconds {
                TileTag(text: GifDuration.label(seconds))
            }
        }
        .overlay(alignment: .topLeading) {
            if item.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10, weight: .bold))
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
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                .frame(width: 20, height: 20)
                .padding(5)
        }
        .accessibilityHidden(true)
    }
}
