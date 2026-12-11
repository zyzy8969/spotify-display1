import Foundation

struct Track: Codable, Identifiable {
    let id: String
    let name: String
    let artists: [Artist]
    let album: Album?
    /// Song length (Spotify `duration_ms`); optional so older cached JSON still decodes.
    var durationMs: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, artists, album
        case durationMs = "duration_ms"
    }
}

/// Where the song is, sampled from a poll and run forward locally (the song bar under the cover).
struct SongClock: Equatable {
    var positionMs: Int
    var durationMs: Int
    var playing: Bool
    var sampledAt: Date

    func positionMs(at now: Date) -> Int {
        let run = playing ? Int(now.timeIntervalSince(sampledAt) * 1000) : 0
        return min(durationMs, max(0, positionMs + run))
    }

    func fraction(at now: Date) -> Double {
        durationMs > 0 ? Double(positionMs(at: now)) / Double(durationMs) : 0
    }
}

struct Artist: Codable {
    let name: String
}

struct Album: Codable {
    let id: String?
    let name: String
    let images: [AlbumImage]
}

struct AlbumImage: Codable {
    let url: String
    let height: Int?
    let width: Int?
}

/// Where `BLEManager.processTrack` is for the current track (UI state only).
enum SendStage: Equatable {
    /// Nothing in flight.
    case idle
    /// Cache lookup / art download / waiting for the board; no new pixels on the display yet.
    case checking
    /// Cache miss: the new cover is known and is being converted or sent; the display keeps the
    /// previous cover until the whole new frame has arrived, then draws it with a transition.
    case preparingFresh
}

/// Codable so the latest one can be kept in `LifetimeStats.last` ("Last time" survives a relaunch).
struct TransferLogEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var timestamp = Date()
    let cacheHit: Bool
    let transitionName: String?
    /// Milliseconds for each phase; nil if skipped (e.g. download skipped on cache hit).
    let cacheCheckMs: Int
    let downloadMs: Int?
    let convertMs: Int?
    let uploadMs: Int?
    let totalMs: Int
    let outcome: String // "ok", "cache hit", or error description
    /// A cache hit on a cover the app saved to SD ahead of time this session (queue prefetch): the
    /// song is new to the person even though the board drew it from its card. Optional so older
    /// saved entries still decode.
    var prefetched: Bool? = nil
    /// A cache hit on a cover saved ahead (queue prefetch) and shown for the first time: new to the
    /// person ("new" pop-up, not "cache"). Optional so older entries decode.
    var firstShow: Bool? = nil
    /// Bytes this transfer sent over BLE (header + body), for the KB/s figure. Nil for cache hits and
    /// older entries.
    var bytes: Int? = nil
    /// The app was in the background (screen off or another app up) when this finished.
    var background: Bool? = nil
    /// Milliseconds the bytes took on air: header write to the last chunk handed to Bluetooth. `uploadMs`
    /// also covers the board drawing its transition and saving to SD before it ACKs.
    var airMs: Int? = nil
    /// What was shown, for the small picture in Live > Last transfers and the Transfers page (owner,
    /// 2026-12-05). Songs: the Spotify track id (its "Saved on your box" thumbnail). Photos and GIFs: a
    /// small JPEG of the picture (GIPHY GIFs are never in Saved on your box). Nil on older entries.
    var thumbID: String? = nil
    var thumbJPEG: Data? = nil
    /// The board's own step times for this picture, in ms (BLE_PROTOCOL 1.42 `TIMES:`), keyed as the board
    /// sends them: new covers `air wait dec dith draw save bytes`, card hits `look load draw`. Nil before 1.42.
    var boardTimes: [String: Int]? = nil

    /// Board steps in the order they happen, with names for the Live detail.
    static let boardStepNames: [(key: String, name: String)] = [
        ("look", "Box: card lookup"), ("load", "Box: read card"),
        ("air", "Box: receiving"), ("wait", "Box: picks it up"), ("dec", "Box: decode"),
        ("dith", "Box: dither"), ("draw", "Box: transition"), ("save", "Box: save to card"),
    ]

    /// BLE speed, KB/s, over `airMs` only. Nil without bytes or air time.
    var kbPerSecond: Double? {
        guard let bytes, let ms = airMs, ms > 0, bytes > 0 else { return nil }
        return Double(bytes) / 1024 / (Double(ms) / 1000)
    }
}

/// Spotify track ids the keychain has shown, saved on the phone. They drive the "cache" / "new" pop-up
/// words only. The light (and the app's line) follows `SavedAhead` instead (owner, 2026-11-23): blue /
/// orange flashes only for a cover the queue prefetch put on the card, never for one shown before.
/// Oldest first, capped (~110 KB at most).
enum PlayedTracks {
    static let storageKey = "playedTrackIds.v2"
    static let cap = 5000

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: storageKey) ?? []
    }

    static func save(_ ids: [String]) {
        UserDefaults.standard.set(Array(ids.suffix(cap)), forKey: storageKey)
    }
}

/// How the keychain's status LED behaves (BLE_PROTOCOL 1.19, 2nd byte of the ffe6 write). Saved on the
/// phone and, since 1.19, on the board too, so its power-on light follows the choice.
enum LightStyle: Int, CaseIterable, Identifiable {
    /// Calm lights: white breathing while looking for the phone, a rainbow on connect, a slow pulse in
    /// the loading colour while a cover comes and draws, one short green pulse once it is on the board, amber
    /// when disconnected.
    case consumer = 0
    /// The per-song lights: blue = cache hit, orange = new song / transfer, blue / orange flashes = saved
    /// ahead, green = done.
    case developer = 1

    var id: Int { rawValue }
    var title: String { self == .consumer ? "Consumer" : "Developer" }
    static let storageKey = "statusLightStyle"
    static var current: LightStyle {
        LightStyle(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .consumer
    }
}

/// The consumer loading pulse's colour (3rd byte of the ffe6 write). Same RGB as firmware `LED_LOAD_RGB`.
enum LoadingColour: Int, CaseIterable, Identifiable {
    case blue = 0, purple, white, amber, pink, teal
    // BLE_PROTOCOL 1.20 (a 1.19 board shows these as blue)
    case orange, yellow, cyan, lavender, coral
    /// The pulse also turns through the hues (0.8 s a turn).
    case rainbow
    /// BLE_PROTOCOL 1.23: any colour from the colour wheel, sent as RGB (`customHex`). A 1.19-1.22
    /// board shows it as blue.
    case custom
    /// BLE_PROTOCOL 1.24: the pulse fades through 1-6 chosen colours (`gradientHexes`). A 1.19-1.23
    /// board shows it as blue.
    case gradient
    /// BLE_PROTOCOL 1.34: no loading light (the song light stays). A pre-1.34 board shows it as blue.
    case none

    var id: Int { rawValue }
    // The named solid cases 0-10 (1.19-1.20) are no longer shown in Settings (owner, 2026-11-24: 13
    // swatches looked cluttered); a saved one is turned into `.custom` with the same RGB by `current`.
    static let customStorageKey = "statusLightCustomRGB"
    static let gradientStorageKey = "statusLightGradient"
    static let gradientMax = 6
    /// The gradient's colours (0xRRGGBB), 1...6 of them; default violet -> blue (palette swatches, so
    /// they go to the LED as tuned).
    static var gradientHexes: [UInt32] {
        let stored = (UserDefaults.standard.array(forKey: gradientStorageKey) as? [Int]) ?? []
        let hexes = stored.prefix(gradientMax).map { UInt32(truncatingIfNeeded: $0) & 0xFFFFFF }
        return hexes.isEmpty ? [0xA028FF, 0x0050FF] : Array(hexes)
    }
    /// The custom loading colour (0xRRGGBB), default blue.
    static var customHex: UInt32 {
        guard let v = UserDefaults.standard.object(forKey: customStorageKey) as? Int else { return 0x0050FF }
        return UInt32(truncatingIfNeeded: v) & 0xFFFFFF
    }
    var title: String {
        switch self {
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .white: return "White"
        case .amber: return "Amber"
        case .pink: return "Pink"
        case .teal: return "Teal"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .cyan: return "Cyan"
        case .lavender: return "Lavender"
        case .coral: return "Coral"
        case .rainbow: return "Rainbow"
        case .custom: return "Custom"
        case .gradient: return "Gradient"
        case .none: return "None"
        }
    }
    var hex: UInt32 {
        switch self {
        case .blue: return 0x0050FF
        case .purple: return 0x7A28FF
        case .white: return 0xFFFFFF
        case .amber: return 0xFFA000
        case .pink: return 0xFF3C8C
        case .teal: return 0x00D2B4
        case .orange: return 0xFF5A00
        case .yellow: return 0xFFD200
        case .cyan: return 0x00C8FF
        case .lavender: return 0xB48CFF
        case .coral: return 0xFF6450
        case .rainbow: return 0xFFFFFF  // not used: the hue turns
        case .custom: return LoadingColour.customHex
        case .gradient: return LoadingColour.gradientHexes[0]  // the app's strip shows the first colour
        case .none: return 0x000000  // not shown: no light
        }
    }
    static let storageKey = "statusLightColour"
    /// The saved choice. An old named solid (0-10, also the default blue) becomes `.custom` with its RGB,
    /// so it shows as the matching swatch (or the wheel) in the new picker.
    static var current: LoadingColour {
        let saved = LoadingColour(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .blue
        guard saved.rawValue <= LoadingColour.coral.rawValue else { return saved }
        UserDefaults.standard.set(Int(saved.hex), forKey: customStorageKey)
        UserDefaults.standard.set(LoadingColour.custom.rawValue, forKey: storageKey)
        return .custom
    }
}

/// How fast a rainbow light turns (BLE_PROTOCOL 1.34), set apart for the loading pulse and the song light.
enum RainbowSpeed: Int, CaseIterable, Identifiable {
    case slow = 0, normal, fast
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .slow: return "Slow"
        case .normal: return "Normal"
        case .fast: return "Fast"
        }
    }
    /// One hue turn of the loading rainbow, seconds (firmware default 0.8).
    var loadingSeconds: Double { [1.6, 0.8, 0.4][rawValue] }
    /// One hue turn of the song rainbow, seconds (firmware default 8).
    var songSeconds: Double { [16, 8, 4][rawValue] }
    static let loadingKey = "statusLightLoadingRainbowSpeed"
    static let songKey = "statusLightSongRainbowSpeed"
    static func stored(_ key: String) -> RainbowSpeed {
        guard let v = UserDefaults.standard.object(forKey: key) as? Int else { return .normal }
        return RainbowSpeed(rawValue: v) ?? .normal
    }
    static var loading: RainbowSpeed { stored(loadingKey) }
    static var song: RainbowSpeed { stored(songKey) }
}

/// The swatches Settings shows for the loading colour and the static song colour (owner, 2026-11-24:
/// ROYGBIV + pink + white). They are sent as RGB (`.custom` / the song colour), so the board needs no table.
enum LightPalette {
    struct Swatch: Hashable {
        let name: String
        let hex: UInt32
    }
    static let swatches: [Swatch] = [
        Swatch(name: "Red", hex: 0xFF0000), Swatch(name: "Orange", hex: 0xFF5A00),
        Swatch(name: "Yellow", hex: 0xFFD200), Swatch(name: "Green", hex: 0x00FF28),
        Swatch(name: "Blue", hex: 0x0050FF), Swatch(name: "Indigo", hex: 0x3C14FF),
        Swatch(name: "Violet", hex: 0xA028FF), Swatch(name: "Pink", hex: 0xFF3C8C),
        Swatch(name: "White", hex: 0xFFFFFF),
    ]
    static func isSwatch(_ hex: UInt32) -> Bool { swatches.contains { $0.hex == hex } }
    /// What to send the LED for a colour chosen in Settings. Swatches are already tuned by eye for the
    /// LED and go as they are; a colour from the colour wheel is a screen (sRGB) colour, so it is
    /// gamma-decoded like the album colour (owner, 2026-11-24) to look the same on the LED.
    static func ledHex(_ hex: UInt32) -> UInt32 {
        isSwatch(hex) ? hex : AlbumLightColour.ledGamma(hex)
    }
}

/// What the keychain's light does while a song is on it and nothing else is lit (BLE_PROTOCOL 1.23,
/// consumer lights only). The loading pulse and green confirm still play on every new cover first.
enum SongLight: Int, CaseIterable, Identifiable {
    case off = 0
    /// A slow rainbow (one colour wheel every 8 s).
    case rainbow
    /// One colour, always the same (`staticHex`).
    case colour
    /// A colour picked from the cover on the board (`AlbumLightColour`), new for every song.
    case album
    /// BLE_PROTOCOL 1.34: fades between 1-6 chosen colours (`fadeHexes`), 3 s each. A pre-1.34 board
    /// reads it as off.
    case fade

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .rainbow: return "Rainbow"
        case .colour: return "Colour"
        case .album: return "Album"
        case .fade: return "Fade"
        }
    }
    static let storageKey = "statusLightSong"
    static let staticStorageKey = "statusLightSongRGB"
    static let fadeStorageKey = "statusLightSongFade"
    /// The song fade's colours (0xRRGGBB), 1...6 of them; default violet -> cyan.
    static var fadeHexes: [UInt32] {
        let stored = (UserDefaults.standard.array(forKey: fadeStorageKey) as? [Int]) ?? []
        let hexes = stored.prefix(LoadingColour.gradientMax).map { UInt32(truncatingIfNeeded: $0) & 0xFFFFFF }
        return hexes.isEmpty ? [0xA028FF, 0x00C8FF] : Array(hexes)
    }
    static var current: SongLight {
        SongLight(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .off
    }
    /// The static song colour (0xRRGGBB), default white.
    static var staticHex: UInt32 {
        guard let v = UserDefaults.standard.object(forKey: staticStorageKey) as? Int else { return 0xFFFFFF }
        return UInt32(truncatingIfNeeded: v) & 0xFFFFFF
    }
}

/// Cache-key sources of covers the queue prefetch stored on the card and that have not been drawn yet
/// ("saved ahead"). Saved on the phone so an app relaunch between the prefetch and the song keeps it.
enum SavedAhead {
    static let storageKey = "savedAheadKeySources.v1"
    static let cap = 200

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? [])
    }

    static func save(_ keys: Set<String>) {
        UserDefaults.standard.set(Array(keys.prefix(cap)), forKey: storageKey)
    }
}

/// The board-ready RGB565 frame of every cover this app converted, on disk (Caches, ~113 KB each), so a
/// cache hit has the frame the instant the board starts drawing it: the app's transition mirror then
/// starts with the board instead of after a download + dither. Oldest files are trimmed past `cap`.
enum FrameCache {
    static let cap = 300
    private static let frameBytes = 115_200

    private static let directory: URL? = {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        // v2 (BLE_PROTOCOL 1.27): frames are now the dithered decode of a JPEG, kept with that JPEG
        // (`.jpg`) so a later send can go as JPEG. v1 frames came from the old phone-only dither.
        let dir = base.appendingPathComponent("frames.v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func url(for keySource: String) -> URL? {
        let name = keySource.md5Digest.map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent(name + ".rgb")
    }

    static func load(_ keySource: String) -> Data? {
        guard let url = url(for: keySource), let data = try? Data(contentsOf: url),
              data.count == frameBytes else { return nil }
        if let jpeg = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("jpg")) {
            JPEGSidecar.store(jpeg, for: data)
        }
        return data
    }

    /// Writes off the caller's thread; the trim runs now and then, not on every save.
    static func save(_ frame: Data, for keySource: String) {
        guard frame.count == frameBytes, let url = url(for: keySource) else { return }
        let jpeg = JPEGSidecar.jpeg(for: frame)
        DispatchQueue.global(qos: .utility).async {
            try? frame.write(to: url, options: .atomic)
            if let jpeg {
                try? jpeg.write(to: url.deletingPathExtension().appendingPathExtension("jpg"), options: .atomic)
            }
            if Int.random(in: 0..<20) == 0 { trim() }
        }
    }

    private static func trim() {
        guard let dir = directory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > cap * 2 else { return }  // a frame and its JPEG per cover
        let dated = files.map { f in
            (f, (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for (f, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - cap * 2) {
            try? FileManager.default.removeItem(at: f)
        }
    }
}

/// All-time totals for Settings > Lifetime stats. Saved on the phone (UserDefaults, a few hundred
/// bytes) so they survive app restarts; `transferLog` only covers the current launch.
struct LifetimeStats: Codable, Equatable {
    var firstRecorded: Date?
    var cachedCovers = 0
    var freshCovers = 0
    var photos = 0
    var cachedMsTotal = 0
    var freshMsTotal = 0
    var fastestFreshMs: Int?
    /// How often each transition was drawn (board names, `TRANSITION:<name>`).
    var transitions: [String: Int] = [:]
    /// The latest counted transfer, for "Last time" (optional, so older saves still load).
    var last: TransferLogEntry?

    static let storageKey = "lifetimeStats.v1"

    static func load() -> LifetimeStats {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let stats = try? JSONDecoder().decode(LifetimeStats.self, from: data) else { return LifetimeStats() }
        return stats
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    /// Counts one finished transfer. Failed ones (any other outcome) are not counted.
    mutating func record(_ entry: TransferLogEntry) {
        switch entry.outcome {
        case "cache hit":
            cachedCovers += 1
            cachedMsTotal += max(0, entry.totalMs)
        case "ok":
            freshCovers += 1
            freshMsTotal += max(0, entry.totalMs)
            fastestFreshMs = min(fastestFreshMs ?? Int.max, max(0, entry.totalMs))
        case "photo":
            photos += 1
        default:
            return
        }
        if let name = entry.transitionName, !name.isEmpty {
            transitions[name, default: 0] += 1
        }
        last = entry
        if firstRecorded == nil { firstRecorded = Date() }
    }

    var covers: Int { cachedCovers + freshCovers }
    var hitRate: Double? { covers > 0 ? Double(cachedCovers) / Double(covers) : nil }
    var averageCachedMs: Int? { cachedCovers > 0 ? cachedMsTotal / cachedCovers : nil }
    var averageFreshMs: Int? { freshCovers > 0 ? freshMsTotal / freshCovers : nil }
    var favouriteTransition: (name: String, count: Int)? {
        guard let best = transitions.max(by: { a, b in a.value < b.value || (a.value == b.value && a.key > b.key) })
        else { return nil }
        return (best.key, best.value)
    }
}

/// One `TRANSITION:<name>` announcement from the board. A new `id` each time, so the same effect twice
/// in a row still counts as a new event.
struct TransitionEvent: Identifiable, Equatable {
    let id = UUID()
    let date = Date()
    let name: String
}

/// One line of the Live tab's terminal.
struct LogLine: Identifiable {
    enum Kind { case info, tx, rx, transition, error }
    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
}

enum SpotifyDisplayError: Error {
    case notConnected
    case conversionFailed
    case bleTimeout
    /// Firmware sent `ERROR:*` on Message and/or Image notify `0x02` while waiting for SUCCESS.
    case bleTransferRejected(String)
    case authFailed
}

extension SpotifyDisplayError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .bleTransferRejected(let reason): return reason
        case .notConnected: return "Not connected to the display."
        case .conversionFailed: return "Could not convert album art."
        case .bleTimeout: return "Timed out waiting for the display."
        case .authFailed: return "Spotify sign-in failed."
        }
    }
}
