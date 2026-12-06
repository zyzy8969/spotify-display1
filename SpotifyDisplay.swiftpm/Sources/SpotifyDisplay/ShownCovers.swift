import SwiftUI
import UIKit
import Combine

/// Songs whose cover the box has shown (a fresh send or a cache hit), saved on the phone for the
/// "Saved on your box" page: title, artist, when it was last on the box and a small thumbnail. The board
/// only reports how many covers it keeps, not which, so this is the phone's own record (no BLE change).
/// Newest first, at most `cap`; Clear covers empties it with the board's card.
@MainActor
final class ShownCovers: ObservableObject {
    static let shared = ShownCovers()
    static let cap = 2000

    /// What the box saved. Nil in entries written before photos and GIFs were listed: a song.
    enum Kind: String, Codable { case song, photo, gif }

    struct Entry: Codable, Identifiable, Equatable {
        /// Spotify track id (songs) or "photo-"/"gif-" + the box's cache key; also the thumbnail's file name.
        let id: String
        var title: String
        var artist: String
        var lastShown: Date
        var kind: Kind? = nil
        // Details for its page in Saved on your box (owner, 2026-12-05). Optional: entries saved before
        // then have none.
        var firstShown: Date? = nil
        var timesShown: Int? = nil
        var album: String? = nil
        /// The box's 16-byte cache key, upper-case hex (what its file on the card is named after).
        var cacheKey: String? = nil
        /// The last time it was shown: from the card (true) or sent over Bluetooth (false), how long it
        /// took, the transition and the bytes sent.
        var lastFromCard: Bool? = nil
        var lastMs: Int? = nil
        var lastTransition: String? = nil
        var lastBytes: Int? = nil

        var resolvedKind: Kind { kind ?? .song }

        /// Where the box keeps it (firmware `cacheFilePath` / `gifCachePath`).
        var cardPath: String? {
            guard let key = cacheKey, key.count == 32 else { return nil }
            if resolvedKind == .gif { return "/gif/\(key.lowercased()).anm" }
            return "/cache/\(key.prefix(2))/v1_\(key).bin"
        }

        /// Counts one more showing and keeps what the transfer log says about it.
        mutating func noteShown(cacheKey key: Data?, log: TransferLogEntry?) {
            let now = Date()
            if firstShown == nil { firstShown = lastShown < now ? lastShown : now }
            lastShown = now
            timesShown = (timesShown ?? 0) + 1
            if let key { cacheKey = key.map { String(format: "%02X", $0) }.joined() }
            if let log {
                lastFromCard = log.cacheHit
                lastMs = log.totalMs
                lastTransition = log.transitionName
                lastBytes = log.bytes
            }
        }
    }

    @Published private(set) var entries: [Entry] = []
    /// Bumped when a thumbnail lands, so the grid redraws.
    @Published private(set) var thumbsVersion = 0

    private var cancellables = Set<AnyCancellable>()
    private var attached = false
    private let cache = NSCache<NSString, UIImage>()

    private let directory: URL? = {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("ShownCovers.v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var indexURL: URL? { directory?.appendingPathComponent("index.json") }

    private init() {
        if let url = indexURL, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
        cache.countLimit = 300
    }

    /// Starts recording. Safe to call more than once (only the first call subscribes). Call it once the
    /// managers exist (ContentView's onAppear); Settings calls it too.
    func attach(bleManager: BLEManager, spotifyManager: SpotifyManager) {
        guard !attached else { return }
        attached = true
        bleManager.$lastConfirmedTrackId
            .compactMap { $0 }
            .sink { [weak self, weak spotifyManager, unowned bleManager] trackId in
                let store: ShownCovers? = self
                let spotify: SpotifyManager? = spotifyManager
                Task { @MainActor in
                    guard let store, let spotify, let track = spotify.currentTrack, track.id == trackId else { return }
                    // The log entry for this showing is written in the same turn as the confirmation.
                    let log = bleManager.transferLog.last.flatMap { $0.thumbID == trackId ? $0 : nil }
                    store.record(track, cacheKey: bleManager.lastConfirmedCacheKey, log: log)
                }
            }
            .store(in: &cancellables)
    }

    /// The cover of `track` is on the box now.
    func record(_ track: Track, cacheKey: Data? = nil, log: TransferLogEntry? = nil) {
        let artist = track.artists.map(\.name).joined(separator: ", ")
        var list = entries
        var entry: Entry
        if let i = list.firstIndex(where: { $0.id == track.id }) {
            entry = list.remove(at: i)
            entry.title = track.name
            entry.artist = artist
        } else {
            entry = Entry(id: track.id, title: track.name, artist: artist, lastShown: Date())
        }
        entry.album = track.album?.name ?? entry.album
        entry.noteShown(cacheKey: cacheKey, log: log)
        list.insert(entry, at: 0)
        commit(list)
        if !hasThumb(track.id), let url = Self.thumbURL(track.album?.images ?? []) {
            let id = track.id
            Task { await self.downloadThumb(id: id, from: url) }
        }
    }

    /// A photo or a GIF from the owner's video is saved on the box's card now. `cacheKey` is the box's own
    /// key for it, so showing the same picture again moves it to the top instead of adding it twice.
    /// `thumbJPEG`: the picture (a GIF's first frame).
    func recordPicture(kind: Kind, cacheKey: Data, thumbJPEG: Data, log: TransferLogEntry? = nil) {
        let id = "\(kind.rawValue)-" + cacheKey.map { String(format: "%02x", $0) }.joined()
        var list = entries
        var entry = Entry(id: id, title: kind == .gif ? "GIF" : "Photo", artist: "", lastShown: Date(), kind: kind)
        if let i = list.firstIndex(where: { $0.id == id }) {
            entry = list.remove(at: i)
        }
        entry.noteShown(cacheKey: cacheKey, log: log)
        list.insert(entry, at: 0)
        commit(list)
        if !hasThumb(id) {
            Task { await self.storeThumb(id: id, data: thumbJPEG) }
        }
    }

    private func commit(_ newList: [Entry]) {
        var list = newList
        if list.count > Self.cap {
            for gone in list[Self.cap...] { removeThumb(gone.id) }
            list = Array(list.prefix(Self.cap))
        }
        entries = list
        saveIndex()
    }

    /// Everything (Clear covers emptied the board's card).
    func removeAll() {
        for entry in entries { removeThumb(entry.id) }
        entries = []
        cache.removeAllObjects()
        saveIndex()
    }

    func thumbnail(for id: String) -> UIImage? {
        if let hit = cache.object(forKey: id as NSString) { return hit }
        guard let url = thumbFile(id), let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: id as NSString)
        return image
    }

    // MARK: Files

    private func thumbFile(_ id: String) -> URL? { directory?.appendingPathComponent(id + ".jpg") }

    private func hasThumb(_ id: String) -> Bool {
        guard let url = thumbFile(id) else { return true }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func removeThumb(_ id: String) {
        if let url = thumbFile(id) { try? FileManager.default.removeItem(at: url) }
        cache.removeObject(forKey: id as NSString)
    }

    private func saveIndex() {
        guard let url = indexURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Spotify's image closest to 300 px (they come as 640 / 300 / 64).
    private static func thumbURL(_ images: [AlbumImage]) -> URL? {
        let best = images.min { abs(($0.width ?? 640) - 300) < abs(($1.width ?? 640) - 300) }
        return best.flatMap { URL(string: $0.url) }
    }

    private func downloadThumb(id: String, from url: URL) async {
        guard let result = try? await URLSession.shared.data(from: url) else { return }
        let (data, response) = result
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return }
        await storeThumb(id: id, data: data)
    }

    private func storeThumb(id: String, data: Data) async {
        guard let image = UIImage(data: data) else { return }
        // 160 px is plenty for a third of the screen and keeps 2000 of them small.
        let side: CGFloat = 160
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        guard entries.contains(where: { $0.id == id }),
              let jpeg = small.jpegData(compressionQuality: 0.8), let file = thumbFile(id) else { return }
        try? jpeg.write(to: file, options: .atomic)
        cache.setObject(small, forKey: id as NSString)
        thumbsVersion &+= 1
    }
}
