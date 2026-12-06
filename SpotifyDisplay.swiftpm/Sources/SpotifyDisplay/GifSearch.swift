import SwiftUI
import UIKit
import ImageIO
import CoreTransferable
import UniformTypeIdentifiers

// MARK: - GIPHY

/// One GIPHY result. GIPHY's media is never stored on the phone (their terms): a saved or starred GIPHY
/// GIF (`GifLibrary`) keeps only these links and is downloaded again when shown.
struct GiphyGIF: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    /// `downsized` (GIPHY's own size, at most 2 MB; usually 480 px or more): what is sent to the keychain, whose
    /// frames are 240 px since BLE 1.31. `fixed_width` (200 px) when there is no `downsized`.
    let sendURL: URL
    /// `fixed_width_small` (100 px wide GIF): the grid preview.
    let previewURL: URL
}

/// What the GIFs tab hands back: a GIPHY GIF to download and show, a video clip already converted, or a
/// recent / starred GIF from `GifLibrary`.
enum GifChoice {
    case giphy(GiphyGIF)
    case video(KeychainAnimation)
    case saved(GifLibrary.Item)
}

/// GIPHY search (https://developers.giphy.com/docs/api/). The API key is the owner's own: Settings /
/// the GIFs tab (`keyDefaultsKey`), else `GiphyAPIKey` in Info.plist. Never committed. A beta key allows
/// 100 calls an hour. "Powered by GIPHY" must show wherever results are shown (the GIFs tab does).
enum GiphyClient {
    static let keyDefaultsKey = "giphyAPIKey"
    static let plistKey = "GiphyAPIKey"
    static let pageSize = 24

    static var apiKey: String? {
        let saved = UserDefaults.standard.string(forKey: keyDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !saved.isEmpty { return saved }
        let plist = (Bundle.main.object(forInfoDictionaryKey: plistKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return plist.isEmpty ? nil : plist
    }

    enum Failure: LocalizedError {
        case noKey, badKey, rateLimited, gone, http(Int)
        var errorDescription: String? {
            switch self {
            case .noKey: return "Add your GIPHY API key to search GIFs."
            case .badKey: return "GIPHY didn\u{2019}t accept that API key. Check it and paste it again."
            case .rateLimited: return "GIPHY\u{2019}s limit for this key is reached (100 searches an hour). Try again later."
            case .gone: return "That GIF isn\u{2019}t on GIPHY any more."
            case .http(let code): return "GIPHY didn\u{2019}t answer properly (error \(code)). Try again in a moment."
            }
        }
    }

    /// `query` empty = trending.
    static func search(_ query: String, offset: Int = 0, limit: Int = pageSize) async throws -> [GiphyGIF] {
        guard let key = apiKey else { throw Failure.noKey }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var c = URLComponents(string: trimmed.isEmpty
                              ? "https://api.giphy.com/v1/gifs/trending"
                              : "https://api.giphy.com/v1/gifs/search")!
        var items = [
            URLQueryItem(name: "api_key", value: key),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "rating", value: "pg-13"),
        ]
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "q", value: trimmed)) }
        c.queryItems = items
        let (data, response) = try await URLSession.shared.data(from: c.url!)
        try check(response)
        return try JSONDecoder().decode(Response.self, from: data).data.compactMap(\.gif)
    }

    /// The GIF to send (downloaded each time it is shown, never kept).
    static func download(_ gif: GiphyGIF) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: gif.sendURL)
        try check(response)
        return data
    }

    private static func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return
        case 401, 403: throw Failure.badKey
        case 404, 410: throw Failure.gone
        case 429: throw Failure.rateLimited
        default: throw Failure.http(code)
        }
    }

    private struct Response: Decodable {
        let data: [Item]
    }

    private struct Rendition: Decodable {
        let url: String?
    }

    private struct Item: Decodable {
        let id: String
        let title: String?
        let images: [String: Rendition]

        var gif: GiphyGIF? {
            func url(_ name: String) -> URL? { images[name]?.url.flatMap(URL.init(string:)) }
            guard let send = url("downsized") ?? url("fixed_width") else { return nil }
            let preview = url("fixed_width_small") ?? url("fixed_width_downsampled") ?? send
            return GiphyGIF(id: id, title: title ?? "", sendURL: send, previewURL: preview)
        }
    }
}

// MARK: - Search state

/// The GIFs tab's search, kept for the whole app run so switching tabs or reopening the Photos page
/// doesn't spend another of the key's 100 calls an hour. Only the newest load may change the results.
@MainActor
final class GifSearchModel: ObservableObject {
    static let shared = GifSearchModel()

    @Published var query = ""
    @Published private(set) var results: [GiphyGIF] = []
    /// The query `results` belong to; nil until the first load.
    @Published private(set) var shownQuery: String?
    @Published private(set) var searching = false
    @Published private(set) var canLoadMore = false
    @Published private(set) var error: String?

    private var loadGen = 0
    /// The empty-search grid is recommendations (owner, 2026-12-04: "instead of trending giphys
    /// recommend gifs"): GIFs for the person's own recent searches and the GIPHY GIFs they showed lately,
    /// mixed. Trending only until there is any of that.
    @Published private(set) var recommending = false
    /// Searches that found something, newest first (kept between runs).
    fileprivate static let seedsKey = "gifRecentSearches"
    fileprivate static let maxSeeds = 8
    /// Pages of recommendations loaded so far (each takes one page per seed).
    private var recommendPage = 0
    /// Recommendations (or trending), kept so clearing the search shows them again without a call.
    /// Refreshed after 15 min.
    private var trending: (gifs: [GiphyGIF], more: Bool, at: Date, page: Int)?
    private let trendingTTL: TimeInterval = 15 * 60

    private init() {}

    /// First open (or trending gone stale): load trending.
    func loadIfNeeded() async {
        if shownQuery == nil {
            await load(reset: true)
        } else if shownQuery == "", let t = trending, Date().timeIntervalSince(t.at) > trendingTTL {
            await load(reset: true)
        }
    }

    /// The ✕ in the search field: back to trending (cached when fresh).
    func clearSearch() {
        query = ""
        if let t = trending, Date().timeIntervalSince(t.at) <= trendingTTL {
            loadGen += 1  // a search still loading must not land over trending
            searching = false
            results = t.gifs
            canLoadMore = t.more
            recommendPage = t.page
            recommending = !Self.seeds().isEmpty
            shownQuery = ""
            error = nil
        } else {
            Task { await load(reset: true) }
        }
    }

    func load(reset: Bool) async {
        guard GiphyClient.apiKey != nil else {
            error = GiphyClient.Failure.noKey.errorDescription
            return
        }
        loadGen += 1
        let gen = loadGen
        let q = reset ? query.trimmingCharacters(in: .whitespacesAndNewlines) : (shownQuery ?? "")
        let offset = reset ? 0 : results.count
        searching = true
        error = nil
        do {
            let seeds = q.isEmpty ? Self.seeds() : []
            let page: [GiphyGIF]
            var more: Bool
            if seeds.isEmpty {
                page = try await GiphyClient.search(q, offset: offset)
                more = page.count == GiphyClient.pageSize
            } else {
                // One small page per seed, interleaved, so no one search fills the grid.
                let nextPage = reset ? 0 : recommendPage + 1
                let per = max(6, GiphyClient.pageSize / seeds.count)
                var lists: [[GiphyGIF]] = []
                for seed in seeds {
                    lists.append((try? await GiphyClient.search(seed, offset: nextPage * per, limit: per)) ?? [])
                }
                guard gen == loadGen else { return }
                if lists.allSatisfy(\.isEmpty) {
                    // Nothing came back (offline, or a bad key): say why, like a normal search would.
                    _ = try await GiphyClient.search(seeds[0], offset: 0, limit: 1)
                }
                var mixed: [GiphyGIF] = []
                for i in 0..<(lists.map(\.count).max() ?? 0) {
                    for list in lists where i < list.count { mixed.append(list[i]) }
                }
                page = mixed
                more = lists.contains { $0.count == per }
                recommendPage = nextPage
            }
            guard gen == loadGen else { return }
            recommending = !seeds.isEmpty
            if reset {
                results = page
            } else {
                let have = Set(results.map(\.id))
                results += page.filter { !have.contains($0.id) }
            }
            shownQuery = q
            canLoadMore = more
            if q.isEmpty { trending = (results, canLoadMore, Date(), recommendPage) }
            if !q.isEmpty, reset, !page.isEmpty { Self.remember(q) }
        } catch {
            guard gen == loadGen else { return }
            self.error = error.localizedDescription
        }
        searching = false
    }
}

// MARK: - Video picking

/// A video picked from the photo library, copied to a temporary file the app owns (deleted after use).
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        // The exact types first, then any movie (owner, 2026-12-06: "it keeps saying could not read that video").
        FileRepresentation(contentType: .quickTimeMovie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            try copy(received.file, ext: "mov")
        }
        FileRepresentation(contentType: .mpeg4Movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            try copy(received.file, ext: "mp4")
        }
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            try copy(received.file, ext: "mov")
        }
    }

    /// Copies the picker's file (it is deleted after this returns). AVFoundation goes by the file's extension, so a
    /// missing or odd one is replaced by the type's own.
    static func copy(_ file: URL, ext fallback: String) throws -> PickedMovie {
        let known = ["mov", "mp4", "m4v", "3gp"]
        let own = file.pathExtension.lowercased()
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(known.contains(own) ? own : fallback)
        try FileManager.default.copyItem(at: file, to: copy)
        return PickedMovie(url: copy)
    }

    /// Last resort when no file came: the video's bytes, written to a .mov.
    static func fromData(_ data: Data) -> PickedMovie? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        return (try? data.write(to: url)) != nil ? PickedMovie(url: url) : nil
    }
}

// MARK: - Animated thumbnails

/// Plays a GIPHY preview in a square, stretched like the keychain shows it. Reduce Motion: first frame.
struct GifThumb: View {
    let url: URL
    @State private var image: UIImage?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    // A UIKit view inside a Button's label takes the touch and the Button never fires
                    // (owner, 2026-11-24: "it doesn't do anything when I click them").
                    AnimatedImageView(image: image)
                        .allowsHitTesting(false)
                } else {
                    theme.artSurface
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
            .task(id: url) {
                let key = (url.absoluteString + (reduceMotion ? "|still" : "")) as NSString
                if let cached = Self.cache.object(forKey: key) {
                    image = cached
                    return
                }
                guard let loaded = try? await URLSession.shared.data(from: url) else { return }
                let data = loaded.0
                let still = reduceMotion
                let decoded = await Task.detached(priority: .userInitiated) {
                    GifThumb.decode(data, still: still)
                }.value
                if let decoded {
                    Self.cache.setObject(decoded, forKey: key, cost: Self.cost(of: decoded))
                }
                image = decoded
            }
    }

    static let side = 128
    static let maxFrames = 20

    /// ~1.3 MB at most per thumb (20 frames x 128 x 128 x 4); the cache keeps ~40 MB.
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 40 << 20
        return c
    }()

    private static func cost(of image: UIImage) -> Int {
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return w * h * 4 * max(1, image.images?.count ?? 1)
    }

    /// Small animated image, stretched to a 128 px square, at most 20 frames.
    nonisolated static func decode(_ data: Data, still: Bool) -> UIImage? {
        guard let frames = AnimationPrep.gifFrames(data, maxFrames: still ? 1 : maxFrames) else { return nil }
        var images: [UIImage] = []
        var total = 0
        for f in frames {
            guard let square = AnimationPrep.squareImage(f.image, side: side) else { continue }
            images.append(UIImage(cgImage: square))
            total += f.ms
        }
        guard let first = images.first else { return nil }
        if still || images.count == 1 { return first }
        return UIImage.animatedImage(with: images, duration: Double(total) / 1000)
    }
}

/// `UIImageView` plays animated `UIImage`s by itself; SwiftUI's `Image` shows only the first frame.
/// `pixelated`: scale up without smoothing, so the keychain's frames look like its screen.
struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage
    var pixelated = false
    /// A change restarts the animation from its first frame (the box's GIF started a loop, BLE 1.35).
    var restartKey = 0
    /// One loop's length; nil = the image's own duration.
    var loopSeconds: Double? = nil

    final class Coordinator {
        var restartKey = Int.min
        weak var image: UIImage?
        var loopSeconds: Double?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.isUserInteractionEnabled = false  // taps belong to the SwiftUI around it
        view.contentMode = .scaleToFill
        view.clipsToBounds = true
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            view.setContentHuggingPriority(.defaultLow, for: axis)
            view.setContentCompressionResistancePriority(.defaultLow, for: axis)
        }
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.layer.magnificationFilter = pixelated ? .nearest : .linear
        let c = context.coordinator
        guard let frames = image.images, frames.count > 1 else {
            if view.image !== image { view.image = image }
            return
        }
        // Frames played by the view itself, so a loop can be restarted and its length set.
        if c.image !== image || c.restartKey != restartKey || c.loopSeconds != loopSeconds {
            c.image = image
            c.restartKey = restartKey
            c.loopSeconds = loopSeconds
            view.stopAnimating()
            view.image = frames[0]
            view.animationImages = frames
            view.animationDuration = loopSeconds ?? image.duration
            view.animationRepeatCount = 0
            view.startAnimating()
        }
    }
}

extension GifSearchModel {
    /// What recommendations are made from, at most 3: the newest searches, then words from the GIPHY GIFs
    /// shown lately ("Happy Dog GIF by Mashable" -> "Happy Dog").
    static func seeds() -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { return }
            out.append(t)
        }
        for q in UserDefaults.standard.stringArray(forKey: seedsKey) ?? [] { add(q) }
        for item in GifLibrary.shared.items {
            guard let title = item.giphy?.title else { continue }
            let head = title.components(separatedBy: " GIF").first ?? title
            if head.count <= 30 { add(head) }
        }
        return Array(out.prefix(3))
    }

    /// A search that found something becomes the newest seed.
    fileprivate static func remember(_ query: String) {
        var list = UserDefaults.standard.stringArray(forKey: seedsKey) ?? []
        list.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        list.insert(query, at: 0)
        UserDefaults.standard.set(Array(list.prefix(maxSeeds)), forKey: seedsKey)
    }
}
