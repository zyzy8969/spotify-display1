import SwiftUI
import CoreBluetooth
import UIKit
import CryptoKit

/// ESP32 GATT contract — repo `spotify-display1`: `docs/BLE_PROTOCOL.md`, `src/main.cpp`, `python/spotify_album_sender.py`.
@MainActor
final class BLEManager: NSObject, ObservableObject {
    @Published private(set) var isConnected = false
    @Published var currentAlbumArt: Data?
    @Published var statusMessage = "Bluetooth…" {
        didSet { if statusMessage != oldValue { log("status  \(statusMessage)", kind: .info) } }
    }
    @Published var isTransferring = false
    @Published var transferProgress: Double = 0
    /// Bytes in the send `transferProgress` is counting (header + payload), for the live KB/s on Now Playing.
    @Published private(set) var transferTotalBytes = 0
    /// Total `.bin` files in `/cache` on the display (from stats / `CACHE_COUNT:`). `nil` until first successful read this connection.
    @Published private(set) var sdCacheEntryCount: Int?
    /// True after connect until the first post-`READY` cache stats request finishes (success or failure).
    @Published private(set) var sdCacheCountLoading = false
    /// Pending debounced re-read of the board's cover count (see `scheduleSDCacheCountRefresh`).
    private var countRefreshTask: Task<Void, Never>?
    /// Increments whenever GATT is fully ready after (re)connect; consumers can use this as a sync session token.
    @Published private(set) var readyEpoch: UInt64 = 0
    /// Backlight level used when the user has never moved the slider.
    static let defaultBrightness: UInt8 = 200
    /// Persisted backlight level. `integer(forKey:)` cannot tell "never set" from a stored 0,
    /// so read the object first — otherwise a fresh install pushes 0 on connect and the display
    /// goes dark (harmless only while the firmware's LEDC channel bug swallowed the write).
    @Published var brightness: UInt8 = {
        guard let stored = UserDefaults.standard.object(forKey: "ble_brightness") as? Int else {
            return BLEManager.defaultBrightness
        }
        return UInt8(clamping: stored)
    }()
    /// Board status LED brightness (BLE_PROTOCOL 1.13, ffe6): 0...255 of the board's own safe cap
    /// (~47 % of the LED's full power). 255 = the cap, 0 = off. Re-sent on every connect.
    @Published private(set) var statusLedLevel: UInt8 = {
        guard let stored = UserDefaults.standard.object(forKey: "ble_status_led") as? Int else { return 255 }
        return UInt8(clamping: stored)
    }()
    /// The connected board has the status-LED characteristic (firmware with BLE_PROTOCOL 1.13+).
    @Published private(set) var boardSupportsStatusLed = false
    /// Board said `CAPS:lights` (BLE_PROTOCOL 1.19): ffe6 takes [level, style, loading colour].
    @Published private(set) var boardSupportsLights = false
    /// Consumer / developer lights and the loading colour (saved on the phone; sent with the level).
    @Published private(set) var lightStyle: LightStyle = .current
    @Published private(set) var loadingColour: LoadingColour = .current
    /// BLE 1.23: the colour-wheel loading colour (used when `loadingColour == .custom`).
    @Published private(set) var customLoadingHex: UInt32 = LoadingColour.customHex
    /// BLE 1.24: the gradient loading colour's 1-6 colours (used when `loadingColour == .gradient`).
    @Published private(set) var gradientHexes: [UInt32] = LoadingColour.gradientHexes
    /// BLE 1.23: what the light does while a song is on the board (consumer lights), and the static colour.
    @Published private(set) var songLight: SongLight = .current
    @Published private(set) var songLightHex: UInt32 = SongLight.staticHex
    /// BLE 1.34: the song fade's 1-6 colours (used when `songLight == .fade`).
    @Published private(set) var songFadeHexes: [UInt32] = SongLight.fadeHexes
    /// BLE 1.34: how fast the loading rainbow and the song rainbow turn.
    @Published private(set) var loadingRainbowSpeed: RainbowSpeed = .loading
    @Published private(set) var songRainbowSpeed: RainbowSpeed = .song
    /// BLE 1.23: the colour picked from the cover on the board (`AlbumLightColour`), for `.album`.
    @Published private(set) var albumLightHex: UInt32 = AlbumLightColour.grey
    /// The loading-colour picker is on screen: the board keeps pulsing the colour (BLE_PROTOCOL 1.21).
    /// Lives here, not in the extension with `setLightPreview`: extensions can't hold stored properties.
    private var lightPreviewHold = false
    /// BLE 1.22: nothing is playing on Spotify; the keychain loops its rainbow (consumer lights).
    private var nothingPlaying = false
    /// When the current connection came up (the consumer rainbow plays from then) and whether one ever
    /// did this launch (then a lost connection is the amber blink, not the white "looking" breathing).
    @Published private(set) var connectedAt: Date?
    @Published private(set) var everConnected = false
    /// Slider settings whose writes are throttled (see `throttledWrite`).
    private enum ThrottledSetting { case brightness, statusLed, lightColour }
    private var lastSettingWriteAt: [ThrottledSetting: Date] = [:]
    private var settingWriteScheduled: Set<ThrottledSetting> = []
    @Published private(set) var transferLog: [TransferLogEntry] = []
    @Published private(set) var currentLivePhase: String? = "idle"
    /// Typed pipeline stage for the UI, so views never parse `currentLivePhase` / `boardAckStatus`
    /// text. UI-only: nothing in the transfer path reads it. Reset to `.idle` on every exit from
    /// `processTrack`, including errors and cancellation.
    @Published private(set) var sendStage: SendStage = .idle
    /// Bumped per `processTrack` call, so an older call unwinding after a skip cannot reset the
    /// newer call's `sendStage` or overwrite its preview art.
    private var sendStageGen: UInt64 = 0
    /// Shows "Cache hit" / "Sent to display" / nil on main screen.
    @Published private(set) var lastTransferResult: String?
    /// Human-readable board confirmation for latest transfer stage.
    @Published private(set) var boardAckStatus: String?
    /// What the Bluetooth link runs at, from the board's `LINK:` message, plus the app's write size:
    /// "2M · 251 B packets · 15.00 ms · MTU 247 · writes 244 B". Nil until the board says.
    @Published private(set) var linkSummary: String?
    /// Bytes per write-without-response this connection (the agreed MTU, capped at `chunkSize`).
    private var lastWriteSize = 0
    /// Bytes the last `writeTransfer` sent, for the transfer log's KB/s; taken by `appendLog`.
    private var lastTransferBytes: Int?
    /// On-air milliseconds of the last `writeTransfer` (header to last chunk handed over); taken by `appendLog`.
    private var lastTransferAirMs: Int?
    /// Track id most recently confirmed on-board (cache hit draw or BLE SUCCESS).
    @Published private(set) var lastConfirmedTrackId: String?
    /// The cache key of that song's cover (for Saved on your box's details). Set just before it.
    private(set) var lastConfirmedCacheKey: Data?
    private let maxLogEntries = 30

    /// Called on MainActor when GATT is fully ready after (re)connect. SpotifyManager registers this for instant resync.
    var onReadyCallback: (() -> Void)?

    /// Called on MainActor for each board heartbeat (`HB` message, every ~1 s while connected).
    /// iOS wakes the suspended app for each notify, so this is the background poll trigger.
    var onHeartbeat: (() -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var statusChar: CBCharacteristic?
    private var cacheChar: CBCharacteristic?
    private var imageChar: CBCharacteristic?
    private var msgChar: CBCharacteristic?
    private var brightnessChar: CBCharacteristic?
    /// Optional (older firmware lacks it); never part of the "GATT ready" check.
    private var statusLedChar: CBCharacteristic?

    // BLE_PROTOCOL 1.39: pairing lock and firmware update (owner, 2026-12-08).
    private let boxUUID = CBUUID(string: "0000FFE7-0000-1000-8000-00805F9B34FB")
    private var boxChar: CBCharacteristic?
    /// The board's firmware build number (`CAPS:fw:<n>`); nil until it says, or for older firmware.
    @Published private(set) var boardFirmwareBuild: Int?
    /// BLE_PROTOCOL 1.40: the box takes update pieces as writes without response (`CAPS:fwfast`).
    private var boardSupportsFastFirmware = false
    /// BLE_PROTOCOL 1.43: update pieces may go over the L2CAP channel (`CAPS:fwl2cap`), record 0x03.
    private var boardSupportsFirmwareL2CAP = false
    /// BLE_PROTOCOL 1.44: the box installs only signed updates (`CAPS:fwsig`); the begin carries build + signature.
    private var boardRequiresSignedFirmware = false
    /// 0...1 while the board's firmware is being replaced, else nil. Songs wait meanwhile.
    @Published private(set) var firmwareProgress: Double?
    @Published private(set) var firmwareError: String?
    /// Why the phone and box could not pair, in words for the person; nil when fine.
    @Published private(set) var pairingProblem: String?
    /// "Forget this box" was used: do not reconnect until asked.
    @Published private(set) var boxForgotten = false
    private var firmwareReply: String?
    private var boxWriteContinuation: CheckedContinuation<Bool, Never>?

    /// The firmware CI puts inside the app (`firmware.bin`, its build number, and since 1.44 `firmware.sig`: build u32 LE
    /// + ECDSA r || s, made by tools/fw_sign.py); absent in other builds. `signature` is nil if CI had no signing key.
    private static let bundledFirmware: (build: Int, data: Data, signature: Data?)? = {
        guard let bin = Bundle.main.url(forResource: "firmware", withExtension: "bin"),
              let version = Bundle.main.url(forResource: "firmware", withExtension: "version"),
              let text = try? String(contentsOf: version, encoding: .utf8),
              let build = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let data = try? Data(contentsOf: bin), !data.isEmpty else { return nil }
        let sig = Bundle.main.url(forResource: "firmware", withExtension: "sig").flatMap { try? Data(contentsOf: $0) }
        return (build, data, sig.flatMap { firmwareSignatureValid($0, build: build) ? $0 : nil })
    }()

    /// A `firmware.sig` is 68 bytes and names the same build as `firmware.version`.
    static func firmwareSignatureValid(_ sig: Data, build: Int) -> Bool {
        guard sig.count == 68 else { return false }
        let b = sig.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
        return b == build
    }

    var firmwareUpdateAvailable: Bool {
        guard let mine = Self.bundledFirmware, let theirs = boardFirmwareBuild else { return false }
        return mine.build > theirs
    }

    /// Sends the app's firmware to the box, which checks it (MD5), writes it to its spare slot and restarts.
    func updateFirmware() async {
        guard let firmware = Self.bundledFirmware, firmwareProgress == nil,
              let p = peripheral, let c = boxChar else { return }
        firmwareError = nil
        firmwareReply = nil
        firmwareProgress = 0
        holdTransferBackgroundTime()
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            firmwareProgress = nil
            UIApplication.shared.isIdleTimerDisabled = false
            releaseTransferBackgroundTime()
        }
        let data = firmware.data
        if boardRequiresSignedFirmware && firmware.signature == nil {
            firmwareError = "This copy of the app has no signed update for your box, so it can't install it."
            return
        }
        let begin = Self.firmwareBeginPacket(for: data, signature: boardRequiresSignedFirmware ? firmware.signature : nil)
        let started = await writeBox(begin, p, c)
        let first = started ? await waitForFirmwareReply(seconds: 10) : nil
        guard first == "FW:ready" else {
            switch first {
            case "FW:error:unsigned", "FW:error:signature":
                firmwareError = "Your box only installs signed updates, and this one isn't. Nothing changed."
            case "FW:error:old":
                firmwareError = "Your box already runs newer software than this app carries. Nothing changed."
            default:
                firmwareError = "Your box could not start the update. Try again."
            }
            return
        }
        let step = max(15, min(507, p.maximumWriteValueLength(for: .withoutResponse) - 5))
        // 1.40: without a reply per piece, as fast as the link takes them (was one round trip each, ~15-20 KB/s;
        // owner, 2026-12-09). A replied piece every 64 keeps the two in step and notices a drop. Needs the box to
        // say so and iOS to see the property (a phone that cached the old one uses the replied path).
        let fast = boardSupportsFastFirmware && c.properties.contains(.writeWithoutResponse)
        let epoch = transferEpoch
        // 1.43: over the L2CAP channel when the box takes it (images there ran 60-76 KB/s against ~45 on GATT).
        if boardSupportsFirmwareL2CAP, l2capLink.isOpen {
            guard await sendFirmwareOverL2CAP(data, epoch: epoch) else {
                firmwareError = "The update stopped: the link to your box dropped. Nothing changed, try again."
                return
            }
        } else {
            var offset = 0
            var piece = 0
            while offset < data.count {
                let n = min(step, data.count - offset)
                var packet = Data([0x02])
                packet.append(Self.littleEndian(offset))
                packet.append(data.subdata(in: offset..<(offset + n)))
                piece += 1
                let last = offset + n >= data.count
                if fast && piece % 64 != 0 && !last {
                    await awaitWriteWindow(peripheral: p, epochAtStart: epoch)
                    guard isConnected, epoch == transferEpoch else {
                        firmwareError = "The update stopped: your box disconnected. Nothing changed, try again."
                        return
                    }
                    p.writeValue(packet, for: c, type: .withoutResponse)
                } else {
                    guard await writeBox(packet, p, c) else {
                        firmwareError = "The update stopped: your box disconnected. Nothing changed, try again."
                        return
                    }
                }
                offset += n
                firmwareProgress = Double(offset) / Double(data.count)
            }
        }
        firmwareReply = nil
        _ = await writeBox(Data([0x03]), p, c)
        // "FW:ok" can be lost as the box restarts; its build number after reconnecting tells either way.
        let reply = await waitForFirmwareReply(seconds: 30)
        if let reply, reply.hasPrefix("FW:error") {
            firmwareError = reply == "FW:error:signature"
                ? "Your box refused the update: its signature didn't match. It still runs the old software."
                : "Your box rejected the update (\(reply.dropFirst("FW:error:".count))). It still runs the old software."
        } else {
            boardFirmwareBuild = nil
        }
    }

    /// The update as L2CAP records `[0x03][len u16 LE][offset u32 LE][bytes]` (BLE_PROTOCOL 1.43). The commit still
    /// goes on GATT; the box waits up to 5 s for pieces still in the channel. False if the channel or link drops.
    private func sendFirmwareOverL2CAP(_ data: Data, epoch: UInt64) async -> Bool {
        var stream = Data(capacity: data.count + 7 * (data.count / 4000 + 2))
        let step = Self.l2capRecordMax - 4
        var o = 0
        while o < data.count {
            let n = min(step, data.count - o)
            stream.append(0x03)
            stream.append(UInt8((n + 4) & 0xFF))
            stream.append(UInt8((n + 4) >> 8))
            stream.append(Self.littleEndian(o))
            stream.append(data.subdata(in: o..<(o + n)))
            o += n
        }
        l2capSending = true  // heartbeats wake a parked loop too
        defer { l2capSending = false }
        var sent = 0
        while sent < stream.count {
            guard isConnected, epoch == transferEpoch else { return false }
            let n = l2capLink.write(stream, from: sent, upTo: stream.count)
            guard n >= 0 else { return false }
            sent += n
            firmwareProgress = Double(sent) / Double(stream.count)
            if sent < stream.count, n == 0 { await awaitL2CAPRoom() }
        }
        log("info    update: \(data.count) B handed to L2CAP", kind: .info)
        return true
    }

    /// [0x01][size u32 LE][MD5 16 bytes]: exactly 21 bytes, or the box ignores it (BLE_PROTOCOL 1.39).
    /// With `signature` (68 bytes from firmware.sig, BLE_PROTOCOL 1.44): 89 bytes, + build u32 LE + r || s.
    static func firmwareBeginPacket(for data: Data, signature: Data? = nil) -> Data {
        var packet = Data([0x01])
        packet.append(littleEndian(data.count))
        packet.append(contentsOf: Insecure.MD5.hash(data: data))
        if let signature, signature.count == 68 { packet.append(signature) }
        return packet
    }

    static func littleEndian(_ value: Int) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private func writeBox(_ data: Data, _ p: CBPeripheral, _ c: CBCharacteristic) async -> Bool {
        guard isConnected, boxChar != nil else { return false }
        return await withCheckedContinuation { continuation in
            boxWriteContinuation = continuation
            writeAcked(data, for: c, on: p)
        }
    }

    private func waitForFirmwareReply(seconds: Double) async -> String? {
        let deadline = Date().addingTimeInterval(seconds)
        while firmwareReply == nil, Date() < deadline, isConnected {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return firmwareReply
    }

    private func finishBoxWrite(_ ok: Bool) {
        boxWriteContinuation?.resume(returning: ok)
        boxWriteContinuation = nil
    }

    /// The box drops its owner and every pairing, then any phone can pair with it by its code again.
    func forgetBox() {
        guard isConnected, let p = peripheral, let c = boxChar else { return }
        boxForgotten = true
        writeAcked(Data([0x04]), for: c, on: p)
    }

    func connectAfterForget() {
        boxForgotten = false
        startScanning()
    }

    private func notePairingError(_ error: Error?) {
        guard let error else { return }
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            pairingProblem = "On this iPhone open Settings > Bluetooth, tap (i) next to Spotify Display, choose Forget This Device, then come back."
        } else if let att = error as? CBATTError,
                  att.code == .insufficientAuthentication || att.code == .insufficientEncryption {
            pairingProblem = "Pairing did not finish. Type the 6-digit code shown on your box. A box already paired to another phone refuses this one."
        }
    }

    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var cacheContinuation: CheckedContinuation<Bool, Error>?
    private var transferContinuation: CheckedContinuation<Void, Error>?
    private var statsContinuation: CheckedContinuation<Int, Error>?
    private var clearContinuation: CheckedContinuation<Void, Error>?
    private var cacheRenderContinuation: CheckedContinuation<Void, Error>?
    /// CoreBluetooth write queue (without-response) drain signal
    private var writeDrainContinuation: CheckedContinuation<Void, Never>?

    /// Generation counters so stale timeout tasks don't cancel a newer continuation.
    private var cacheCheckGen: UInt64 = 0
    private var statsCheckGen: UInt64 = 0
    private var readyCheckGen: UInt64 = 0
    private var cacheRenderGen: UInt64 = 0
    private var clearCheckGen: UInt64 = 0
    private var transferTimeoutGen: UInt64 = 0
    private var writeDrainGen: UInt64 = 0
    /// Write-window waits ended by the 5 ms re-check instead of `peripheralIsReady` (this transfer).
    private var drainFallbacks = 0
    /// Write-window waits this transfer.
    private var drainWaits = 0
    /// Image-characteristic writes with response not yet answered (header, and background chunks).
    private var imageWriteAcksPending = 0
    /// Chunks of this transfer sent with response because the app was in the background.
    private var ackedWrites = 0
    /// Chunks of this transfer sent without response in background rounds.
    private var fastWrites = 0
    /// Cap on one background round's fast burst is 4x this (~37 KB at 290 B).
    private static let backgroundBatchWrites = 32
    /// BLE_PROTOCOL 1.29: the board sends `RX:<bytes>` every this many bytes of a transfer (`CAPS:rxcredit`; 1024 in build 128 was slower).
    private static let rxCreditStep = 2048
    /// Payload bytes the board has reported receiving (`RX:`), this transfer.
    private var boardRxBytes = 0
    /// Background rounds of this transfer that an `RX:` notify woke.
    private var creditWakes = 0
    private var boardIdleGen: UInt64 = 0

    /// Replies the board still owes for requests this app sent, even after the app stopped waiting
    /// (a skip cancels the app's wait, not the board's work). The firmware keeps one cache-check flag
    /// and one key, and its replies carry no song id, so a check sent while one is owed gets the old
    /// song's answer matched to the new song. `processTrack` waits these out before asking again.
    private var cacheReplyOwed = false
    private var imageAckOwed = false
    private var boardIdleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Cap on waiting for an owed reply: a cache hit replies only after its transition finishes.
    private let boardIdleTimeoutNs: UInt64 = 8_000_000_000

    private var sawReady = false
    /// Ensures `readyEpoch` increments at most once per BLE connection even if characteristics discovery runs more than once.
    private var readyEpochCommittedForConnection = false
    private var awaitingImageComplete = false
    private var awaitingCacheRenderConfirm = false
    private var cacheRenderConfirmed = false
    /// Last transition announced by firmware via `MESSAGE` notify (`TRANSITION:<name>`).
    @Published private(set) var lastTransitionName: String?
    /// Every `TRANSITION:` announcement (cache hits since 1.7, fresh draws too since 1.12). The main
    /// cover replays it so the app shows the effect the board just drew.
    @Published private(set) var transitionEvent: TransitionEvent?
    /// The LE RGB565 frame the board shows now, i.e. what its next transition starts from. Set when
    /// the board starts drawing a frame (`TRANSITION_START`) and again when a draw is confirmed:
    /// a fresh send's bytes, a cache hit's downloaded cover converted exactly like a send (so it
    /// matches the SD copy), a photo's bytes. nil = waiting screen (after a disconnect) or unknown.
    @Published private(set) var boardFrame: Data? {
        didSet { updateAlbumLight() }
    }
    /// Newest `TRANSITION_START` (BLE_PROTOCOL 1.13): the board is about to draw a transition.
    /// `newFrame` is filled in when the app has it (for a cache hit, once the cover is converted).
    @Published private(set) var transitionStart: TransitionStartEvent?
    /// What the board was last asked to draw, so a `TRANSITION_START` knows its new frame. The board
    /// works on one request at a time (the app waits out owed replies), so the newest one is it.
    private enum DrawRequest {
        case image(Data)
        case cacheCheck(Task<Data?, Never>)
    }
    private var lastDrawRequest: DrawRequest?
    /// Bumped per draw request; a late cache-hit conversion only sets `boardFrame` if none came after.
    private var drawRequestGen: UInt64 = 0
    /// Bumped per `TRANSITION_START`: what the board shows is the frame of the newest one.
    private var transitionStartGen: UInt64 = 0
    /// The newest transition was a cache hit whose picture is still being converted: the board shows
    /// that picture, not `boardFrame`, so the next transition's old frame must wait for it. (Before, a
    /// quick skip dropped the late picture and the app's next transition started from the cover before,
    /// flashing an old song.) Cleared when it lands.
    private var boardFrameTask: Task<Data?, Never>?
    /// Cache-key sources of covers stored ahead of time this session (prefetch). A later cache hit on
    /// one of them is a song the person has not seen yet: the pop-up says "new", not "cache".
    private var prefetchedKeySources: Set<String> = SavedAhead.load() {
        didSet { SavedAhead.save(prefetchedKeySources) }
    }
    /// Songs the keychain has shown (`PlayedTracks`), oldest first, plus a set for lookups.
    private var playedTrackOrder: [String] = PlayedTracks.load()
    private lazy var playedTrackSet: Set<String> = Set(playedTrackOrder)

    /// The keychain is showing this song.
    private func markTrackPlayed(_ trackId: String) {
        guard !trackId.isEmpty, !playedTrackSet.contains(trackId) else { return }
        playedTrackSet.insert(trackId)
        playedTrackOrder.append(trackId)
        if playedTrackOrder.count > PlayedTracks.cap + 200 {
            playedTrackOrder.removeFirst(playedTrackOrder.count - PlayedTracks.cap)
            playedTrackSet = Set(playedTrackOrder)
        }
        PlayedTracks.save(playedTrackOrder)
    }
    private var mirror: TransitionMirror { TransitionMirror.shared }
    /// Rolling terminal-style log for the Live tab (newest last).
    @Published private(set) var eventLog: [LogLine] = []
    private let maxLogLines = 300
    /// Board said `CAPS:transitions` (BLE_PROTOCOL 1.12): it takes the enabled-transitions mask, the
    /// display-only header byte, and announces fresh draws.
    @Published private(set) var boardSupportsTransitionMask = false
    /// The mask last written to the board on this connection (nil = none yet). Cleared on disconnect.
    private var sentTransitionMask: TransitionPrefs.Mask128?
    /// The transition the app chose for the draw it is asking for (`prepareDrawTransition`).
    private var chosenTransition: UInt8?
    /// This round of the app's shuffle bag, and the last pick (never repeated back to back).
    private var transitionBagUsed = Set<Int>()
    /// Tells the board whether its own screens (start-up, searching, connected) are night or day
    /// (BLE_PROTOCOL 1.33): magic 0xCAC4E1F1 little-endian, then 0 = night / 1 = day, padded to 20 bytes.
    /// Only to boards that said `CAPS:daynight`. No reply.
    func applyBoardTheme() {
        if boardSupportsDayNight, isConnected, let p = peripheral, let c = cacheChar {
            let dark = UserDefaults.standard.object(forKey: ThemeID.darkStorageKey) as? Bool ?? true
            var packet = Data([0xF1, 0xE1, 0xC4, 0xCA, dark ? 0x00 : 0x01])
            packet.append(Data(count: 15))
            writeAcked(packet, for: c, on: p)
            log("tx      board screens: \(dark ? "night" : "day")", kind: .tx)
        }
        // The words follow the board's day / night too (Automatic colours: black band + white words at night,
        // white band + black words by day; owner 2026-12-06: switching did not change them). Always redrawn:
        // the app's copy follows even when nothing can be sent, and `refreshSongText` only sends what changed
        // (its signature holds the colours).
        refreshSongText()
    }

    private var lastPickedTransition: Int?
    /// Board said `CAPS:speeds` (BLE_PROTOCOL 1.14): it takes the transition-speeds write and appends
    /// the speed it used to `TRANSITION_START`.
    @Published private(set) var boardSupportsSpeeds = false
    /// Board said `CAPS:daynight` (BLE_PROTOCOL 1.33): its own screens follow the app's day / night.
    @Published private(set) var boardSupportsDayNight = false
    /// Board said `CAPS:songtext` (BLE_PROTOCOL 1.36): it paints the title / artist band over the cover.
    @Published private(set) var boardSupportsSongText = false
    /// The Aa button (owner, 2026-12-06): "Aa on = the words stay on every song until Aa is pressed again (never
    /// timed)". Kept between launches; switched by the button beside the title or a tap on the title or artist.
    /// Pressing it while a flash is showing turns it on (the words stay); pressing it off takes the words away
    /// and they do not flash again for the song that is up.
    @Published var songTextOn: Bool = UserDefaults.standard.bool(forKey: "songTextOn") {
        didSet {
            UserDefaults.standard.set(songTextOn, forKey: "songTextOn")
            // Aa off: the words go, and the timed ones stay away for the rest of this song.
            skipTimedFor = songTextOn ? nil : (lastConfirmedTrackId ?? playingTrackId)
            songTextAheadUntil = .distantPast
            refreshSongText()
        }
    }
    /// Settings > Song details > "Title and artist" (owner, 2026-12-08): with Aa off, the words fade in 1 s after
    /// the cover is on the box (and / or at the end of the song), stay for N seconds, then fade out. On by default.
    @Published var songTextFlashOn: Bool = UserDefaults.standard.object(forKey: "songTextFlashOn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(songTextFlashOn, forKey: "songTextFlashOn")
            skipTimedFor = nil
            songTextAheadUntil = .distantPast
            refreshSongText()
        }
    }
    /// How long the timed words stay, 1...30 seconds (key `songTextFlashSeconds`, default 5; 1 s since 2026-12-09).
    @Published var songTextFlashSeconds: Int = {
        let v = UserDefaults.standard.object(forKey: "songTextFlashSeconds") as? Int ?? 5
        return min(30, max(1, v))
    }() {
        didSet {
            UserDefaults.standard.set(songTextFlashSeconds, forKey: "songTextFlashSeconds")
            refreshSongTextSoon()
        }
    }
    /// At the start of the song, at the end, or both (key `songTextWhen`).
    @Published var songTextWhen: SongTextWhen = SongTextWhen(
        rawValue: UserDefaults.standard.string(forKey: "songTextWhen") ?? "") ?? .start {
        didSet {
            UserDefaults.standard.set(songTextWhen.rawValue, forKey: "songTextWhen")
            songTextAheadUntil = .distantPast
            refreshSongText()
        }
    }
    /// Board said `CAPS:songtext3` (BLE_PROTOCOL 1.38): it times the words itself, so they work with the phone asleep.
    @Published private(set) var boardSupportsSongText3 = false
    /// Settings greys the timed words out for a connected older board.
    var songTextTimedUsable: Bool { boardSupportsSongText3 || !isConnected }
    /// How long after the cover is drawn the words start fading in. 0 since 2026-12-11 (owner: "once green light starts
    /// thats when it should start fading the song details in"): the box's green light starts as the cover is drawn.
    /// Was 1300 ms (the green's length: words after the green). Boxes before that firmware still wait for the green.
    static let songTextDelayMs = 0
    /// A box without `CAPS:words`: the app's copy comes when the green light is done, by the clock (no margin;
    /// owner, 2026-12-09).
    private static let songTextMirrorDelay = Double(songTextDelayMs) / 1000
    /// Board said `CAPS:words` (BLE_PROTOCOL 1.41): it sends "WORDS" as its words start to appear, and the app's
    /// copy comes on that (owner, 2026-12-09: the words sometimes came on the phone before the box; "no margin").
    private var boardSaysWords = false
    /// When the box last said `WORDS` (1.41). Published: the main screen holds words back after a photo until then.
    @Published private(set) var lastWordsAt = Date.distantPast
    private var wordsWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// Returns when the box says "WORDS" (or said it after `since`), or at `deadline` if it never does.
    private func waitForBoxWords(since: Date, until deadline: Date) async {
        guard lastWordsAt < since else { return }
        let id = UUID()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            wordsWaiters[id] = c
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000))
                self?.wordsWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func boxSaidWords() {
        lastWordsAt = Date()
        let waiting = wordsWaiters
        wordsWaiters = [:]
        waiting.values.forEach { $0.resume() }
    }

    // MARK: The app's copy of the words, in step with the box

    /// Every write with response goes out in order and is answered in order (`writeAcked`), so the answer to the
    /// last packet of a words message means the box has all of it. The app's copy of the words changes then, not
    /// when the button is pressed (owner, 2026-12-08: Aa "shows quicker on the app than on the box").
    private var ackedWritesIssued = 0
    private var ackedWritesDone = 0
    private var pendingSongTextMirror: (target: Int, layout: SongTextLayout?)?
    private var pendingMirrorTimeout: Task<Void, Never>?

    private func writeAcked(_ data: Data, for c: CBCharacteristic, on p: CBPeripheral) {
        ackedWritesIssued &+= 1
        p.writeValue(data, for: c, type: .withResponse)
    }

    private func ackedWriteFinished() {
        if ackedWritesDone < ackedWritesIssued { ackedWritesDone &+= 1 }
        if let pending = pendingSongTextMirror, ackedWritesDone >= pending.target { flushSongTextMirror() }
    }

    /// Shows `layout` on the app's cover once every write sent so far is answered (at most 1.5 s from now).
    private func setSongTextMirrorAfterWrites(_ layout: SongTextLayout?) {
        pendingSongTextMirror = (ackedWritesIssued, layout)
        pendingMirrorTimeout?.cancel()
        pendingMirrorTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { self?.flushSongTextMirror() }
        }
        if ackedWritesDone >= ackedWritesIssued { flushSongTextMirror() }
    }

    private func flushSongTextMirror() {
        pendingMirrorTimeout?.cancel()
        pendingMirrorTimeout = nil
        guard let pending = pendingSongTextMirror else { return }
        pendingSongTextMirror = nil
        showSongTextMirror(pending.layout)
    }

    private var mirrorAfterGreen: Task<Void, Never>?

    /// The app's copy of words that stay: like the box, new words come once the cover's green light is done
    /// (`songTextDelayMs` after DRAWN; owner, 2026-12-09), not with the cover. Changes to words already shown,
    /// and taking them away, happen at once.
    private func showSongTextMirror(_ layout: SongTextLayout?) {
        mirrorAfterGreen?.cancel()
        mirrorAfterGreen = nil
        if boardSaysWords, isConnected, let layout, layout.mask != songTextLayout?.mask {
            // In at the box's own start (its "WORDS"), at most 1.5 s past the green light if it never comes.
            let green = drawnAt.map { Double(Self.songTextDelayMs) / 1000 - Date().timeIntervalSince($0) } ?? 0
            if green > 0.05 { songTextLayout = nil }  // a new cover: no words on it until the box's come
            let since = Date().addingTimeInterval(-0.3)
            let deadline = Date().addingTimeInterval(max(0, green) + 1.5)
            mirrorAfterGreen = Task { @MainActor [weak self] in
                await self?.waitForBoxWords(since: since, until: deadline)
                guard !Task.isCancelled, let self else { return }
                self.songTextLayout = layout
                self.mirrorAfterGreen = nil
            }
            return
        }
        guard let layout, layout.mask != songTextLayout?.mask, let drawn = drawnAt else {
            songTextLayout = layout
            return
        }
        let wait = Self.songTextMirrorDelay - Date().timeIntervalSince(drawn)
        guard wait > 0.05 else {
            songTextLayout = layout
            return
        }
        songTextLayout = nil
        mirrorAfterGreen = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.songTextLayout = layout
            self.mirrorAfterGreen = nil
        }
    }

    // MARK: The Aa button

    /// Taps that came while the box was still taking the last change (its writes, then its fade): odd = one more
    /// switch is owed once it has landed, like the photo flip's queued taps (owner, 2026-12-09: "make the button
    /// anti spam just like the image flip"). The button shows the state it will end on at once.
    @Published private(set) var songTextQueuedFlips = 0
    private var songTextButtonReadyAt = Date.distantPast
    private var songTextQueueTask: Task<Void, Never>?

    /// What the Aa button shows: the state the words are going to, including queued taps.
    var songTextButtonOn: Bool { songTextOn != (songTextQueuedFlips == 1) }

    func pressSongTextButton() {
        if pendingSongTextMirror != nil || Date() < songTextButtonReadyAt {
            songTextQueuedFlips ^= 1
            runSongTextQueue()
            return
        }
        songTextOn.toggle()
        // The box is busy fading for this long; taps meanwhile wait their turn.
        songTextButtonReadyAt = Date().addingTimeInterval(Double(songTextFadeMs) / 1000 * 0.6)
    }

    private func runSongTextQueue() {
        guard songTextQueueTask == nil else { return }
        songTextQueueTask = Task { @MainActor [weak self] in
            while let me = self, me.pendingSongTextMirror != nil || Date() < me.songTextButtonReadyAt {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            guard let self else { return }
            self.songTextQueueTask = nil
            if self.songTextQueuedFlips == 1 {
                self.songTextQueuedFlips = 0
                self.pressSongTextButton()
            }
        }
    }

    // MARK: Live preview on the box while Song details is open

    /// Song details is open: the box shows the words, drawn with the settings being edited, the whole time
    /// (owner, 2026-12-08: "when ur editing the song details in settings it should show live on board").
    @Published private(set) var songTextPreviewing = false
    /// The preview ended during this song: its start-of-song words are not shown again (only the end ones).
    private var previewEndedFor: String?

    func setSongTextPreview(_ on: Bool) {
        guard on != songTextPreviewing else { return }
        songTextPreviewing = on
        if !on && !songTextOn {
            previewEndedFor = lastConfirmedTrackId ?? playingTrackId
            // A 1.37 box keeps words that stay until told otherwise; a timed message does not take them away.
            if boardSupportsSongText2, isConnected, let p = peripheral, let c = cacheChar, let sent = lastSongTextKey {
                let dark = UserDefaults.standard.object(forKey: ThemeID.darkStorageKey) as? Bool ?? true
                writeSongText2Off(key: sent, style: songTextStyle(dark: dark), peripheral: p, characteristic: c)
                lastSongTextKey = nil
                lastSongTextSig = nil
            }
        }
        songTextAheadUntil = .distantPast
        refreshSongText()
    }

    /// Settings changes come in bursts (a colour wheel, a slider): one send at a time, the newest settings, and
    /// only once the box has answered the last one, so the writes never pile up.
    private var refreshSoonTask: Task<Void, Never>?
    private func refreshSongTextSoon() {
        guard refreshSoonTask == nil else { return }
        refreshSoonTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            var waited = 0
            while let me = self, me.ackedWritesDone < me.ackedWritesIssued, waited < 40 {
                try? await Task.sleep(nanoseconds: 25_000_000)
                waited += 1
            }
            self?.refreshSoonTask = nil
            self?.refreshSongText()
        }
    }

    private var skipTimedFor: String?                       // Aa was switched off during this song
    private var songTextAheadUntil = Date.distantPast       // words for the next cover are on their way: leave them be
    private var coverShown: (trackId: String, at: Date)?    // when the box last confirmed a song cover
    private var songClockNote: (trackId: String, clock: SongClock)?
    private var mirrorTask: Task<Void, Never>?              // the app's copy of the box's timing
    private var mirrorKey: String?

    /// Where the song is, from the poll: the end-of-song words follow pauses and seeks.
    func noteSongClock(trackId: String, clock: SongClock) {
        songClockNote = (trackId, clock)
        if songTextFlashOn && !songTextOn && songTextWhen != .start { refreshSongText() }
    }

    /// When the end-of-song words should begin: they are gone just as the song ends. Nil when paused or unknown.
    private func songTextEndStart(trackId: String) -> Date? {
        guard songTextWhen != .start, let note = songClockNote, note.trackId == trackId, note.clock.playing else { return nil }
        let songEnd = note.clock.sampledAt.addingTimeInterval(Double(note.clock.durationMs - note.clock.positionMs) / 1000)
        guard songEnd > Date() else { return nil }
        return songEnd.addingTimeInterval(-(Double(songTextFlashSeconds) + Double(songTextFadeMs) / 500 + 0.5))
    }

    private func songTextTiming(trackId: String) -> SongTextTiming {
        SongTextTiming(start: songTextWhen != .end && previewEndedFor != trackId, delayMs: Self.songTextDelayMs, holdMs: songTextFlashSeconds * 1000,
                       endInMs: songTextEndStart(trackId: trackId).map { Int(max(0, $0.timeIntervalSinceNow) * 1000) })
    }

    /// Changes when the box must be told the timing again (not on every poll).
    private func songTextTimingSignature(trackId: String) -> String {
        let clock = songTextWhen == .start ? nil : songClockNote.flatMap { $0.trackId == trackId ? $0.clock : nil }
        let at = clock.map { "\($0.sampledAt.timeIntervalSince1970)/\($0.positionMs)/\($0.playing)" } ?? "-"
        return "\(songTextWhen.rawValue)|\(songTextFlashSeconds)|\(songTextFadeMs)|\(at)|\(previewEndedFor == trackId)"
    }

    private func stopSongTextMirror() {
        mirrorTask?.cancel(); mirrorTask = nil; mirrorKey = nil
    }

    /// Shows the words on the app's cover when the box does. Restarts only when something about the timing changed.
    private func scheduleSongTextMirror(trackId: String, layout: SongTextLayout) {
        let shownAt = coverShown.flatMap { $0.trackId == trackId ? $0.at : nil }
        let key = "\(trackId)|\(layout.mask.hashValue)|\(shownAt?.timeIntervalSince1970 ?? 0)|\(songTextTimingSignature(trackId: trackId))"
        guard key != mirrorKey else { return }
        stopSongTextMirror()
        mirrorKey = key
        let length = Double(songTextFadeMs) / 1000 + Double(songTextFlashSeconds)
        var windows: [(Date, Date)] = []
        if songTextWhen != .end, previewEndedFor != trackId, let shownAt {
            let from = shownAt.addingTimeInterval(Self.songTextMirrorDelay)
            windows.append((from, from.addingTimeInterval(length)))
        }
        if let from = songTextEndStart(trackId: trackId) { windows.append((from, from.addingTimeInterval(length))) }
        let now = Date()
        if !windows.contains(where: { $0.0 <= now && now < $0.1 }) { songTextLayout = nil }
        let followBox = boardSaysWords
        mirrorTask = Task { @MainActor [weak self] in
            for (from, to) in windows.sorted(by: { $0.0 < $1.0 }) where to > Date() {
                var hideAt = to
                if followBox {
                    // Listen from a little before the expected start; in when the box says "WORDS" (1.41).
                    let listenFrom = from.addingTimeInterval(-2)
                    try? await Task.sleep(nanoseconds: UInt64(max(0, listenFrom.timeIntervalSinceNow) * 1_000_000_000))
                    if Task.isCancelled { return }
                    await self?.waitForBoxWords(since: listenFrom, until: from.addingTimeInterval(1.5))
                    if Task.isCancelled { return }
                    let said = self?.lastWordsAt ?? .distantPast
                    let started = said >= listenFrom ? said : Date()
                    hideAt = started.addingTimeInterval(length)
                    if hideAt <= Date() { continue }
                } else {
                    try? await Task.sleep(nanoseconds: UInt64(max(0, from.timeIntervalSinceNow) * 1_000_000_000))
                    if Task.isCancelled { return }
                }
                self?.songTextLayout = layout
                try? await Task.sleep(nanoseconds: UInt64(max(0, hideAt.timeIntervalSinceNow) * 1_000_000_000))
                if Task.isCancelled { return }
                self?.songTextLayout = nil
            }
        }
    }

    /// The band now over the song cover (nil = none), for the app's copy.
    @Published private(set) var songTextLayout: SongTextLayout?
    /// Title and artist of each song the app has sent, by track id (the names come from `SpotifyManager`).
    private var songNames: [String: (title: String, artist: String)] = [:]
    private var lastSongTextKey: Data?

    /// The song Now shows, for when the box's cover was sent before this launch (no names for it here).
    private var playingTrackId: String?

    func noteSongNames(trackId: String, title: String, artist: String, playing: Bool = false) {
        songNames[trackId] = (title, artist)
        if playing {
            let changed = playingTrackId != trackId
            playingTrackId = trackId
            if (songTextOn && songTextLayout == nil) || (changed && songTextFlashOn) { refreshSongText() }
        }
    }

    /// Title and artist of the song the box shows (or the one playing), for Settings' preview.
    var currentSongNames: (title: String, artist: String)? {
        lastConfirmedTrackId.flatMap { songNames[$0] } ?? playingTrackId.flatMap { songNames[$0] }
    }

    /// Board said `CAPS:songtext2` (BLE_PROTOCOL 1.37): whole-screen words, own colours, dim, fade, and words
    /// sent ahead with HOLD so they arrive with the cover. Older boards keep the 1.36 band messages.
    @Published private(set) var boardSupportsSongText2 = false
    /// The 1.37 look can be used: the board has it, or none is connected yet (the choice is then only previewed
    /// in the app and nothing is sent). Settings greys the new choices out for a connected older board.
    var songText2Usable: Bool { boardSupportsSongText2 || !isConnected }

    /// Settings > Song details (owner, 2026-12-06). Kept between launches; every change redraws at once.
    /// Colours: 'auto' (black band + white words at night, white + black by day), 'cover' (a colour taken from the
    /// song's album cover, with white or black words that read on it) or 'custom' (key `songTextColors`).
    @Published var songTextColourMode: SongTextColourMode = SongTextColourMode(
        rawValue: UserDefaults.standard.string(forKey: "songTextColors") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(songTextColourMode.rawValue, forKey: "songTextColors"); refreshSongTextSoon() }
    }
    /// Alignment (key `songTextAlign`): `.auto` until the owner picks one = right for a band, left for the whole
    /// screen. Mask layout is app-side only; nothing about it goes over the air.
    @Published var songTextAlign: SongTextAlign = SongTextAlign(
        rawValue: UserDefaults.standard.string(forKey: "songTextAlign") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(songTextAlign.rawValue, forKey: "songTextAlign"); refreshSongTextSoon() }
    }
    /// Typeface of the words (key `songTextFont`; app-side only, like the alignment).
    @Published var songTextFont: SongTextFont = SongTextFont(
        rawValue: UserDefaults.standard.string(forKey: "songTextFont") ?? "") ?? .standard {
        didSet { UserDefaults.standard.set(songTextFont.rawValue, forKey: "songTextFont"); refreshSongTextSoon() }
    }
    /// How long the words fade in and out, in milliseconds (key `songTextFadeMs`; Slow 1500 / Normal 1000 /
    /// Fast 500, default Normal). Goes out as `fadeMs` in the next words message; the app's copy uses it too.
    @Published var songTextFadeMs: Int = {
        let v = UserDefaults.standard.object(forKey: "songTextFadeMs") as? Int ?? SongTextFade.normal.rawValue
        return SongTextFade(rawValue: v)?.rawValue ?? SongTextFade.normal.rawValue
    }() {
        didSet { UserDefaults.standard.set(songTextFadeMs, forKey: "songTextFadeMs"); refreshSongTextSoon() }
    }
    @Published var songTextBgHex: UInt32 = UInt32(truncatingIfNeeded: UserDefaults.standard.object(forKey: "songTextBgHex") as? Int ?? 0x000000) {
        didSet { UserDefaults.standard.set(Int(songTextBgHex), forKey: "songTextBgHex"); refreshSongTextSoon() }
    }
    @Published var songTextFgHex: UInt32 = UInt32(truncatingIfNeeded: UserDefaults.standard.object(forKey: "songTextFgHex") as? Int ?? 0xFFFFFF) {
        didSet { UserDefaults.standard.set(Int(songTextFgHex), forKey: "songTextFgHex"); refreshSongTextSoon() }
    }
    /// 'bottom', 'top' or 'screen' (key `songTextPlace2`; `songTextPlace` was the 1.36 bottom / top choice).
    @Published var songTextPlace: SongTextPlace = {
        let d = UserDefaults.standard
        return SongTextPlace(rawValue: d.string(forKey: "songTextPlace2") ?? d.string(forKey: "songTextPlace") ?? "") ?? .bottom
    }() {
        didSet { UserDefaults.standard.set(songTextPlace.rawValue, forKey: "songTextPlace2"); refreshSongTextSoon() }
    }
    /// Top / bottom band: how far the art under the band is pulled toward its colour, 30...100 percent (100 = solid,
    /// the old look; owner 2026-12-09: "for top or bottom you should be able to dim just like whole screen").
    /// The box already blends every place by `dim` (1.37 `st2Build`), so this is app-side only.
    @Published var songTextBandDim: Int = {
        let v = UserDefaults.standard.object(forKey: "songTextBandDim") as? Int ?? 100
        return min(100, max(30, v))
    }() {
        didSet { UserDefaults.standard.set(songTextBandDim, forKey: "songTextBandDim"); refreshSongTextSoon() }
    }
    /// Whole screen only: how far the art is pulled toward the background colour, 30...85 percent.
    @Published var songTextDim: Int = {
        let v = UserDefaults.standard.object(forKey: "songTextDim") as? Int ?? 55
        return min(85, max(30, v))
    }() {
        didSet { UserDefaults.standard.set(songTextDim, forKey: "songTextDim"); refreshSongTextSoon() }
    }

    var songTextLook: SongTextLook {
        // 1.37 boards always get the plain band / screen look.
        if songText2Usable { return .band }
        return SongTextLook(rawValue: UserDefaults.standard.string(forKey: "songTextLook") ?? "") ?? .band
    }

    /// The place the words really go: the whole screen needs a 1.37 board, else bottom or top.
    var songTextEffectivePlace: SongTextPlace {
        songText2Usable ? songTextPlace : (songTextPlace == .top ? .top : .bottom)
    }

    /// The colour mode really used: Album cover and Custom need a 1.37 board (an older one keeps black / white).
    var songTextEffectiveColourMode: SongTextColourMode {
        songText2Usable ? songTextColourMode : .auto
    }

    /// The alignment really used (`auto` resolved for the place the words go).
    var songTextEffectiveAlign: SongTextAlign {
        songTextAlign.resolved(screen: songTextEffectivePlace == .screen)
    }

    /// Colours taken from covers, by cover key (this session). Filled when the cover's art is in hand.
    private var coverColourByKey: [Data: SongTextCoverColours] = [:]

    /// The colours of the cover the box shows now (nil = not known).
    var currentCoverColours: SongTextCoverColours? {
        lastConfirmedCacheKey.flatMap { coverColourByKey[$0] }
    }

    private func noteCoverColours(art: Data, key: Data) {
        if coverColourByKey[key] != nil { return }
        guard let image = UIImage(data: art), let colours = SongTextCoverColour.colours(from: image) else { return }
        if coverColourByKey.count > 300 { coverColourByKey.removeAll() }
        coverColourByKey[key] = colours
    }

    /// The colours, place and dim the board (and the app's copy) use right now. `cover`: colours to use in
    /// Album cover mode instead of the shown cover's (Settings' preview); without any the words are Automatic.
    func songTextStyle(dark: Bool, cover: SongTextCoverColours? = nil, coverKey: Data? = nil) -> SongTextStyle {
        let place = songTextEffectivePlace
        let dim = place == .screen ? songTextDim : songTextBandDim
        let fade = songTextFadeMs
        switch songTextEffectiveColourMode {
        case .custom:
            return SongTextStyle(bg: songTextBgHex & 0xFFFFFF, fg: songTextFgHex & 0xFFFFFF, dim: dim, place: place, fadeMs: fade)
        case .cover:
            if let c = cover ?? coverKey.flatMap({ coverColourByKey[$0] }) ?? currentCoverColours {
                return SongTextStyle(bg: c.bg, fg: c.fg, dim: dim, place: place, fadeMs: fade)
            }
        case .auto:
            break
        }
        return SongTextStyle.automatic(dark: dark, place: place, dim: dim, fadeMs: fade)
    }

    /// The words laid out for the style they are drawn in.
    /// Laid-out words by title, artist, place and alignment: drawing them takes a moment, and Aa should answer at
    /// once (owner, 2026-12-09), so a song's words are drawn once and reused.
    private var songTextLayoutCache: [String: SongTextLayout] = [:]

    private func songTextLayoutFor(_ names: (title: String, artist: String), style: SongTextStyle) -> SongTextLayout? {
        let screen = style.place == .screen
        let align = songTextAlign.resolved(screen: screen)
        let key = "\(names.title)\u{1F}\(names.artist)\u{1F}\(screen)\u{1F}\(align.rawValue)\u{1F}\(songTextFont.rawValue)"
        if let hit = songTextLayoutCache[key] { return hit }
        guard let made = SongTextRenderer.make(title: names.title, artist: names.artist, screen: screen, align: align,
                                              font: songTextFont)
        else { return nil }
        if songTextLayoutCache.count > 24 { songTextLayoutCache.removeAll() }
        songTextLayoutCache[key] = made
        return made
    }

    private var lastSongTextSig: String?
    /// Set when the words may be missing from the box although the app thinks it sent them (after a reconnect, or
    /// when the box returns from a photo or GIF to the music): the next confirmed cover sends them again.
    private var songTextResendOnConfirm = false

    /// The cover is confirmed on the box: 1.36 boards took the old band away with the old cover, so it is sent
    /// again; a 1.37 board already has the words (sent ahead with HOLD), `refreshSongText` skips an identical send,
    /// except after a reconnect or a photo / GIF (`songTextResendOnConfirm`, owner 2026-12-06: the words did not
    /// come back), when they go once more.
    private func songTextCoverConfirmed() {
        songTextAheadUntil = .distantPast
        coverShown = lastConfirmedTrackId.map { (trackId: $0, at: Date()) }
        if !boardSupportsSongText2 || songTextResendOnConfirm { lastSongTextKey = nil; lastSongTextSig = nil }
        songTextResendOnConfirm = false
        refreshSongText()
    }

    private func songText2Packet(key: Data, offset: Int, total: Int, rows: Int, style: SongTextStyle,
                                 hold: Bool, mask: Data?, timing: SongTextTiming? = nil) -> Data {
        // 24-byte header: magic F3 E1 C4 CA, tag, offset, total, rows, place, dim, flags, fadeMs, bg RGB, fg RGB.
        // With timing (1.38): magic F4, flags bit0 START / bit1 FADE / bit2 END, then 8 more header bytes.
        var packet = Data([timing == nil ? 0xF3 : 0xF4, 0xE1, 0xC4, 0xCA])
        packet.append(key.prefix(4))
        packet.append(UInt8(offset & 0xFF)); packet.append(UInt8((offset >> 8) & 0xFF))
        packet.append(UInt8(total & 0xFF)); packet.append(UInt8((total >> 8) & 0xFF))
        packet.append(UInt8(max(0, min(240, rows))))
        let place: UInt8
        switch style.place {
        case .bottom: place = 0
        case .top: place = 1
        case .screen: place = 3
        }
        packet.append(place)
        packet.append(UInt8(max(0, min(100, style.dim))))
        if let timing {
            packet.append(UInt8(0x02 | (timing.start ? 0x01 : 0) | (timing.endInMs != nil ? 0x04 : 0)))
        } else {
            packet.append(hold ? 0x03 : 0x02)  // bit0 HOLD, bit1 FADE (always)
        }
        let fade = max(0, min(65535, style.fadeMs))  // Slow 1500 / Normal 1000 / Fast 500 (owner 2026-12-06)
        packet.append(UInt8(fade & 0xFF)); packet.append(UInt8((fade >> 8) & 0xFF))
        packet.append(UInt8((style.bg >> 16) & 0xFF)); packet.append(UInt8((style.bg >> 8) & 0xFF)); packet.append(UInt8(style.bg & 0xFF))
        packet.append(UInt8((style.fg >> 16) & 0xFF)); packet.append(UInt8((style.fg >> 8) & 0xFF)); packet.append(UInt8(style.fg & 0xFF))
        if let timing {
            let delay = max(0, min(65535, timing.delayMs)), stay = max(0, min(65535, timing.holdMs))
            let end = UInt32(max(0, timing.endInMs ?? 0))
            packet.append(contentsOf: [UInt8(delay & 0xFF), UInt8(delay >> 8), UInt8(stay & 0xFF), UInt8(stay >> 8),
                                       UInt8(end & 0xFF), UInt8((end >> 8) & 0xFF), UInt8((end >> 16) & 0xFF), UInt8(end >> 24)])
        }
        if let mask { packet.append(mask) }
        return packet
    }

    /// Sends the words (BLE 1.37) for the cover with `key` in pieces of up to 480 mask bytes, in order, with
    /// response. A cache-characteristic write like the cache check, but it has its own magic and gets no reply,
    /// so `cacheReplyOwed` / `imageAckOwed` are untouched and the board never takes it for a cache check.
    private func writeSongText2(_ layout: SongTextLayout, key: Data, style: SongTextStyle, hold: Bool,
                                peripheral p: CBPeripheral, characteristic c: CBCharacteristic,
                                timing: SongTextTiming? = nil) {
        let total = layout.mask.count
        var offset = 0
        while offset < total {
            let n = min(480, total - offset)
            let packet = songText2Packet(key: key, offset: offset, total: total, rows: layout.rows, style: style,
                                         hold: hold, mask: layout.mask.subdata(in: offset..<(offset + n)), timing: timing)
            writeAcked(packet, for: c, on: p)
            offset += n
        }
    }

    /// Total 0: the board fades the words away (or drops them if it still holds them for a cover not drawn yet).
    private func writeSongText2Off(key: Data, style: SongTextStyle, peripheral p: CBPeripheral, characteristic c: CBCharacteristic) {
        let packet = songText2Packet(key: key, offset: 0, total: 0, rows: 1, style: style, hold: false, mask: nil)
        writeAcked(packet, for: c, on: p)
    }

    private func songTextSignature(key: Data, layout: SongTextLayout, style: SongTextStyle) -> String {
        let tag = key.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(tag)|\(style.place.rawValue)|\(style.dim)|\(style.bg)|\(style.fg)|\(style.fadeMs)|\(layout.rows)|\(layout.mask.hashValue)"
    }

    /// BLE 1.37 pre-send: as soon as the cover's cache key is known (before the cache check or the image goes
    /// out) the words go ahead with HOLD, so the board shows them as that cover is drawn: they arrive with the
    /// cover, not after it. Called from `processTrack` after any owed reply is in (the write is not a cache
    /// check and gets no reply). Never for photos or GIFs (`photoHold`).
    ///
    /// Ordering (owner, 2026-12-06: the words showed up after the cover): this is called from `processTrack`
    /// before `checkCacheHit` and before any image bytes, for cache hits and fresh sends alike, and the write is
    /// `.withResponse` on the same characteristic as the cache check, so CoreBluetooth delivers it first. The tag
    /// is the first 4 bytes of the key of the cover about to be drawn. Prefetch (store-only probes) draws
    /// nothing and sends none. `artDownload`: the cover's download, awaited only in Album cover mode when its
    /// colours are not known yet (the words need them).
    func preSendSongText(trackId: String, cacheKey: Data, artDownload: Task<Data, Error>?) async {
        // Aa, or timed words (which a 1.38 box starts by itself once this cover is drawn).
        let timed = !songTextOn && !songTextPreviewing && songTextFlashOn && boardSupportsSongText3 && skipTimedFor != trackId
        guard boardSupportsSongText2, !photoHold, isConnected, cacheKey.count >= 4,
              songTextOn || songTextPreviewing || timed else { return }
        if songTextEffectiveColourMode == .cover, coverColourByKey[cacheKey] == nil, let artDownload {
            if let art = try? await artDownload.value { noteCoverColours(art: art, key: cacheKey) }
        }
        guard boardSupportsSongText2, !photoHold, isConnected, let names = songNames[trackId],
              let p = peripheral, let c = cacheChar else { return }
        let dark = UserDefaults.standard.object(forKey: ThemeID.darkStorageKey) as? Bool ?? true
        let style = songTextStyle(dark: dark, coverKey: cacheKey)
        guard let layout = songTextLayoutFor(names, style: style) else { return }
        // Always sent (no dedupe): the board may have dropped the words when it redrew this same cover.
        let timing = (songTextOn || songTextPreviewing) ? nil : songTextTiming(trackId: trackId)
        writeSongText2(layout, key: cacheKey, style: style, hold: timing == nil, peripheral: p, characteristic: c,
                       timing: timing)
        lastSongTextKey = cacheKey
        lastSongTextSig = songTextSignature(key: cacheKey, layout: layout, style: style)
            + (timing == nil ? "" : "|" + songTextTimingSignature(trackId: trackId))
        // Until this cover is confirmed, nothing for the old one may replace these words on the box.
        songTextAheadUntil = Date().addingTimeInterval(20)
        log("tx      song text ahead (\(timing == nil ? "hold" : "timed")), \(layout.rows) rows", kind: .tx)
    }

    /// Sends (or takes away) the words for the song cover on the box. 1.36 boards: cache characteristic,
    /// magic 0xCAC4E1F2 LE, the cover's key's first 4 bytes, u16 offset, u16 total, style, position, rows, 0,
    /// then up to 480 mask bytes; the board ignores it unless that cover is on its screen. 1.37 boards
    /// (`boardSupportsSongText2`): magic 0xCAC4E1F3, see `songText2Packet`. No reply either way.
    func refreshSongText() {
        let names = lastConfirmedTrackId.flatMap { songNames[$0] } ?? playingTrackId.flatMap { songNames[$0] }
        let available = !photoHold && names != nil
        let trackId = lastConfirmedTrackId ?? playingTrackId
        // Song details open: the words stay up on the box while they are edited (`setSongTextPreview`).
        let stay = (songTextOn || songTextPreviewing) && available
        let timed = !stay && songTextFlashOn && available && trackId != nil && skipTimedFor != trackId
        let dark = UserDefaults.standard.object(forKey: ThemeID.darkStorageKey) as? Bool ?? true
        let style = songTextStyle(dark: dark)
        let layout = (stay || timed) ? names.flatMap { songTextLayoutFor($0, style: style) } : nil
        let mirrorNow = !(timed && layout != nil && trackId != nil)
        let issuedBefore = ackedWritesIssued
        if !mirrorNow, let layout, let trackId {
            pendingSongTextMirror = nil
            scheduleSongTextMirror(trackId: trackId, layout: layout)
        } else {
            stopSongTextMirror()
        }
        // The app's copy changes when the box has the words (or at once, when nothing was sent).
        defer {
            if mirrorNow {
                if ackedWritesIssued != issuedBefore {
                    setSongTextMirrorAfterWrites(layout)
                } else if let pending = pendingSongTextMirror {
                    pendingSongTextMirror = (pending.target, layout)
                } else {
                    showSongTextMirror(layout)
                }
            }
        }
        // The box does not show this cover yet (after a reconnect or a photo / GIF): the words go with the
        // cover's draw (pre-send) and once it is confirmed (`songTextCoverConfirmed`), not before.
        guard !songTextResendOnConfirm, Date() >= songTextAheadUntil else { return }
        guard boardSupportsSongText, isConnected, let p = peripheral, let c = cacheChar,
              let key = lastConfirmedCacheKey, key.count >= 4 else { return }

        if boardSupportsSongText2 {
            // Timed words need a 1.38 box; an older one only shows them with Aa.
            guard let layout, stay || boardSupportsSongText3 else {
                // Take away what was sent (and, if different, what the board shows now).
                if let sent = lastSongTextKey {
                    writeSongText2Off(key: sent, style: style, peripheral: p, characteristic: c)
                    if sent.prefix(4) != key.prefix(4) { writeSongText2Off(key: key, style: style, peripheral: p, characteristic: c) }
                    lastSongTextKey = nil
                    lastSongTextSig = nil
                    log("tx      song text off", kind: .tx)
                }
                return
            }
            let timing = stay ? nil : trackId.map { songTextTiming(trackId: $0) }
            let sig = songTextSignature(key: key, layout: layout, style: style)
                + (stay ? "" : "|" + songTextTimingSignature(trackId: trackId ?? ""))
            if sig == lastSongTextSig { return }  // already sent ahead (or already shown): nothing to do
            writeSongText2(layout, key: key, style: style, hold: false, peripheral: p, characteristic: c, timing: timing)
            lastSongTextKey = key
            lastSongTextSig = sig
            log("tx      song text, \(layout.rows) rows", kind: .tx)
            return
        }

        let style36: UInt8 = songTextLook == .onArt ? 2 : (dark ? 0 : 1)
        let place: UInt8 = songTextPlace == .top ? 1 : 0
        guard let layout, stay else {
            if lastSongTextKey != nil {
                var off = Data([0xF2, 0xE1, 0xC4, 0xCA])
                off.append(key.prefix(4))
                off.append(contentsOf: [0, 0, 0, 0, style36, place, 0, 0])
                writeAcked(off, for: c, on: p)
                lastSongTextKey = nil
                log("tx      song text off", kind: .tx)
            }
            return
        }
        let total = layout.mask.count
        var offset = 0
        while offset < total {
            let n = min(480, total - offset)
            var packet = Data([0xF2, 0xE1, 0xC4, 0xCA])
            packet.append(key.prefix(4))
            packet.append(UInt8(offset & 0xFF))
            packet.append(UInt8(offset >> 8))
            packet.append(UInt8(total & 0xFF))
            packet.append(UInt8(total >> 8))
            packet.append(contentsOf: [style36, place, UInt8(layout.rows), 0])
            packet.append(layout.mask.subdata(in: offset..<(offset + n)))
            writeAcked(packet, for: c, on: p)
            offset += n
        }
        lastSongTextKey = key
        log("tx      song text, \(layout.rows) rows", kind: .tx)
    }
    /// Board said `CAPS:t128` (BLE_PROTOCOL 1.15): transitions 52-116 exist, it reads the 128-bit mask
    /// and takes speeds for all 117 indices.
    @Published private(set) var boardSupports128 = false
    /// Board said `CAPS:next` (BLE_PROTOCOL 1.16): it takes the one-shot next-draw transition write.
    @Published private(set) var boardSupportsNextTransition = false
    /// Board said `CAPS:newsong` (BLE_PROTOCOL 1.17): it takes the new-song cache check.
    @Published private(set) var boardSupportsNewSong = false
    /// Board said `CAPS:anim` (BLE_PROTOCOL 1.25): it takes 16-byte "ANIM" headers and plays GIFs.
    @Published private(set) var boardSupportsAnimation = false
    /// What the keychain's status LED shows right now, for the app's line under the cover. Every change
    /// is tied to a BLE message the board sends at the same moment it changes the LED (firmware
    /// `ledSetMode` next to the notify), so the two stay in step (owner, 2026-11-23):
    /// - `.off` until the board answers (nothing lit on either side);
    /// - cache miss reply -> `.new` (orange) until DRAWN;
    /// - `TRANSITION_START` of a cache hit -> `.cache` (blue), or `.ahead` (blue / orange flashes) for a
    ///   cover the queue prefetch saved ahead (`SavedAhead`);
    /// - `DRAWN` -> green (`drawnAt`), then off.
    enum BoardLight: Equatable {
        case off, cache, new
        case ahead(since: Date)
    }
    @Published private(set) var boardLight: BoardLight = .off
    /// When the board last said `DRAWN` (its LED turns green at that moment).
    @Published private(set) var drawnAt: Date?
    /// The board has drawn a picture since this connection began (owner, 2026-12-06: "app should always
    /// reflect what's on board"). Until then the box shows its own screen (boot logo, then searching or
    /// ready), so the app's cover spot shows that screen too instead of the cover. Cleared on every connect
    /// and disconnect; set by DRAWN / CACHE_RENDERED / SUCCESS, or after `boardScreenGrace` as a fallback
    /// so a lost reply can't leave the mirror up.
    @Published private(set) var boardShowsPicture = false
    private var boardScreenGen = 0
    static let boardScreenGrace: TimeInterval = 10
    /// main.cpp READY_SCREEN_DELAY_MS: on a connect with nothing to draw the box swaps its logo for
    /// "play something" after this long.
    static let readyScreenAfter: TimeInterval = 1.5

    private func boardScreenUp() {
        boardShowsPicture = false
        boardScreenGen &+= 1
        let gen = boardScreenGen
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.boardScreenGrace) { [weak self] in
            guard let self, gen == self.boardScreenGen, self.isConnected else { return }
            self.boardShowsPicture = true
        }
    }
    /// When the board's consumer loading pulse started for the current cover: its miss reply, or (a cache
    /// hit) its `TRANSITION_START`. Reset with each new cache check. The app line pulses in the same phase.
    @Published private(set) var loadingSince: Date?
    /// The cache check in flight was sent with the new-song magic because its cover was saved ahead.
    private var checkIsSavedAhead = false
    /// What a song cover shows when it lands.
    enum DrawnKind: Equatable {
        /// Played before, from the card: "cache".
        case cache
        /// Never played, but its cover was already on the card: "cache" and "new".
        case both
        /// Never played, sent fresh: "new".
        case new
    }
    /// The word(s) to pop, published when the board says `DRAWN` (BLE_PROTOCOL 1.18), i.e. when the
    /// keychain turns green. `popupForNextDraw` is what the current song send will show.
    struct DrawnPopup: Equatable {
        let id = UUID()
        let kind: DrawnKind
    }
    @Published private(set) var drawnPopup: DrawnPopup?
    private var popupForNextDraw: DrawnKind?
    /// The song the next `DRAWN` puts on screen: marked as played right then, so a skip that cuts the
    /// send short on the phone still counts (going back to it is "cache").
    private var trackForNextDraw: String?
    /// The view set this for a photo <-> cover swap: the next draw this app asks for (the photo, or the
    /// cover coming back) plays Card Flip on the keychain, like the app's card. Cleared once sent.
    var flipNextDraw = false
    /// Card Flip (header index 23).
    static let swapFlipTransition: UInt8 = 23
    /// A photo the person uploaded is on the display: Spotify sends are paused until `endPhotoHold()`.
    @Published private(set) var photoHold = false {
        // Spotify takes the display back (or the link dropped): no GIF is playing any more.
        didSet {
            if !photoHold { playingAnimation = nil }
            if oldValue != photoHold {
                // Back to the music from a photo / GIF: the board draws the cover again, and the words must come
                // with it (owner, 2026-12-06: Aa stayed on but no words after a photo). Sent again once the cover
                // is confirmed; the pre-send (`preSendSongText`) covers the draw itself.
                if oldValue && !photoHold {
                    songTextResendOnConfirm = true
                    lastSongTextKey = nil; lastSongTextSig = nil  // the box's picture changed: nothing of ours is on it
                }
                refreshSongText()
            }
        }
    }
    /// The GIF on the keychain right now (BLE_PROTOCOL 1.25), as the cover plays it: the board's own
    /// 120 px frames and timing. nil when anything else is shown.
    @Published private(set) var playingAnimation: UIImage?
    /// BLE 1.35: bumped at each `ANIM_LOOP:` (the board's GIF showed frame 0), so the cover's copy restarts
    /// in step with the box.
    @Published private(set) var animLoopCount = 0
    /// How long the board's last full loop really took (nil until one finished): the cover's copy plays at
    /// this length.
    @Published private(set) var animLoopSeconds: Double?
    /// The app is in the foreground (BLE 1.35): sent as the status-light write's last byte, so the board's
    /// per-loop GIF notify never wakes the phone in the background.
    private var appOnScreen = true

    func setAppOnScreen(_ on: Bool) {
        guard on != appOnScreen else { return }
        appOnScreen = on
        writeStatusLight()
    }
    /// A whole GIF is going over BLE right now (5-10 s): the main screen says so.
    @Published private(set) var sendingAnimation = false
    /// Rough send time of that GIF, in seconds.
    @Published private(set) var sendingAnimationSeconds = 0
    /// The last picture shown by hand was a GIF (not a photo): a cover tap brings the GIF back.
    @Published private(set) var lastPictureIsGIF = false
    /// The last GIF's first frame (JPEG), for the card behind the song cover.
    @Published private(set) var lastGIFPoster: Data?
    /// Board said `CAPS:replay` (BLE_PROTOCOL 1.26): it can show its last GIF again from memory.
    @Published private(set) var boardSupportsAnimReplay = false
    /// Board said `CAPS:animjpeg` (BLE_PROTOCOL 1.27): "ANIM" transfers may carry JPEG frames (format
    /// 0x02). Cleared on disconnect, and for the connection after an `ERROR: Animation JPEG…`.
    private var boardSupportsAnimJPEG = false
    /// Board said `CAPS:animdelta` (BLE_PROTOCOL 1.28): "ANIM" may carry format 0x03, frames as changed
    /// rectangles. Cleared like `boardSupportsAnimJPEG`.
    private var boardSupportsAnimDelta = false
    /// Board said `CAPS:animcache` (BLE_PROTOCOL 1.28): it can keep GIFs on its SD card by key. Used only
    /// for GIFs made from the owner's videos (`KeychainAnimation.keepOnKeychain`), never GIPHY ones.
    private var boardSupportsAnimCache = false
    /// Board said `CAPS:anim240` (BLE_PROTOCOL 1.31): it plays 240 x 240 JPEG GIFs of up to 192 frames.
    private var boardSupportsAnim240 = false
    /// BLE_PROTOCOL 1.29: the board reports transfer progress (`RX:<bytes>`), which wakes a backgrounded app.
    private var boardSupportsRxCredit = false
    /// BLE_PROTOCOL 1.30: image transfers over an L2CAP channel, opened after the board says `CAPS:l2cap:<psm>`.
    /// GATT stays the fallback (channel not open yet, failed, or an older board).
    private let l2capLink = L2CAPLink()
    private var l2capOpening = false
    /// The channel failed or would not open: GATT for the rest of this connection.
    private var l2capUnusable = false
    /// A transfer is writing into the channel: the board's heartbeat also wakes it.
    private var l2capSending = false
    /// Largest record payload (the board takes up to 4096). A skip stops at the next record boundary.
    private static let l2capRecordMax = 4096

    /// The last GIF sent, kept ready to show again (replay, or a re-send without converting it again).
    struct PreparedAnimation {
        let animation: KeychainAnimation
        let raw: Data
        /// What goes over the air: the deflated `raw` (1.25), the `jpegPayload` (1.27, `isJPEG`) or the
        /// `deltaPayload` (1.28, `isJPEG` and `isDelta`).
        let packed: Data
        var isJPEG = false
        var isDelta = false
        let firstFrame: Data
        let preview: UIImage?

        /// What the board compares a replay against (1.26): frame count u16 + raw size u32 + packed size
        /// u32, padded to the 16 bytes of a cache key.
        /// The board's SD GIF cache key (1.28): MD5 of the header's format byte and what goes over the air.
        var cacheKey: Data {
            var d = Data([isDelta ? 0x03 : (isJPEG ? 0x02 : 0x01)])
            d.append(packed)
            return Data(Insecure.MD5.hash(data: d))
        }

        var replayKey: Data {
            var key = Data()
            withUnsafeBytes(of: UInt16(animation.count).littleEndian) { key.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(raw.count).littleEndian) { key.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(packed.count).littleEndian) { key.append(contentsOf: $0) }
            key.append(Data(count: 16 - key.count))
            return key
        }
    }
    private var lastPreparedAnimation: PreparedAnimation?
    /// There is a GIF to bring back with a cover tap.
    var canShowGIFAgain: Bool { lastPreparedAnimation != nil }
    /// The photo up is the automatic start-up picture, not one the person chose: the first song that
    /// plays ends the hold (`SpotifyManager.sendIfNeeded`) instead of waiting for "Back to Spotify".
    @Published private(set) var photoHoldIsStartup = false
    /// The last photo the person uploaded (square JPEG), so tapping the cover can show it again.
    /// In memory only: gone when the app quits.
    @Published private(set) var lastPhotoJPEG: Data?

    /// Set in `centralManager(_:willRestoreState:)` and consumed when the central becomes `.poweredOn`.
    private var pendingRestoredPeripheral: CBPeripheral?

    /// Lets an in-flight album transfer finish after the app moves to background (best-effort, seconds).
    private var transferBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// Cancels the 8 s `SUCCESS` wait when the firmware ACKs early (saves idle sleep + CPU).
    private var imageSuccessTimeoutTask: Task<Void, Never>?

    /// Incremented on `cancelOngoingTransfer()` and `failPending` so in-flight `processTrack` / `sendRGB565` abort cooperatively.
    private var transferEpoch: UInt64 = 0
    private var activeDownloadTask: Task<Data, Error>?

    private let serviceUUID = CBUUID(string: "0000FFE0-0000-1000-8000-00805F9B34FB")
    private let statusUUID = CBUUID(string: "0000FFE1-0000-1000-8000-00805F9B34FB")
    private let cacheUUID = CBUUID(string: "0000FFE2-0000-1000-8000-00805F9B34FB")
    private let imageUUID = CBUUID(string: "0000FFE3-0000-1000-8000-00805F9B34FB")
    private let messageUUID = CBUUID(string: "0000FFE4-0000-1000-8000-00805F9B34FB")
    private let brightnessUUID = CBUUID(string: "0000FFE5-0000-1000-8000-00805F9B34FB")
    private let statusLedUUID = CBUUID(string: "0000FFE6-0000-1000-8000-00805F9B34FB")

    /// Same as firmware `IMAGE_SIZE` (240×240×2).
    private let imagePayloadBytes = 115_200
    private let chunkSize = 512
    private let cacheMagic = UInt32(0xDEADBEEF)
    /// BLE_PROTOCOL 1.8 prefetch: "is this cover on SD?" without drawing it.
    private let cacheProbeMagic = UInt32(0xDEADBEE0)
    /// BLE_PROTOCOL 1.17: a normal cache check for a song the keychain has never shown (orange LED).
    private let cacheNewSongMagic = UInt32(0xDEADBEE1)
    /// BLE_PROTOCOL 1.8 prefetch: image header transition byte meaning "save to SD, don't draw".
    private let storeOnlyTransition: UInt8 = 0xFE
    /// BLE_PROTOCOL 1.12: header byte meaning "draw it, don't save it to SD" (photo upload).
    private let displayOnlyTransition: UInt8 = 0xFD
    /// BLE_PROTOCOL 1.12: Cache characteristic write carrying the enabled-transitions bitmask.
    private let transitionMaskMagic = UInt32(0xCAC4E1EB)
    /// BLE_PROTOCOL 1.32: the phone's clock (`sendClock`).
    private let clockMagic = UInt32(0xCAC4E1F0)
    /// BLE_PROTOCOL 1.16: one-shot transition for the next drawn frame.
    private let nextTransitionMagic = UInt32(0xCAC4E1ED)
    /// BLE_PROTOCOL 1.11: image header format byte for a raw-DEFLATE payload (10-byte header).
    private let deflateFormat: UInt8 = 0x01
    /// BLE_PROTOCOL 1.27: image header format byte for a 240x240 baseline JPEG the board decodes and
    /// dithers itself (10-byte header, raw size still 115,200).
    private let jpegFormat: UInt8 = 0x02
    /// BLE_PROTOCOL 1.25: first 4 bytes of the 16-byte animation header ("ANIM").
    private let animMagic = UInt32(0x4D49_4E41)
    /// BLE_PROTOCOL 1.26: Cache characteristic write "show the GIF you still hold" (+ its identity).
    private let animReplayMagic = UInt32(0xCAC4_E1EE)
    /// BLE_PROTOCOL 1.28: a GIF by key, from the board's memory or SD card (0x01 shown, 0x00 send it).
    private let animCacheMagic = UInt32(0xCAC4_E1EF)
    private let jpegDeltaFormat: UInt8 = 0x03
    /// Board said `CAPS:deflate` (in reply to the stats request sent on every connect). Cleared on
    /// disconnect, and for the rest of the connection if the board ever fails to inflate a frame.
    private var boardSupportsDeflate = false
    /// Board said `CAPS:jpeg` (BLE_PROTOCOL 1.27). Cleared on disconnect, and for the rest of the
    /// connection if the board ever fails to decode one (the frame then goes deflated / raw).
    private var boardSupportsJPEG = false
    /// Below this saving a frame goes raw: inflating costs the board ~20 ms, not worth it for <10%.
    private let minDeflateSaving = 0.9
    /// Must match `main.cpp` stats request magic.
    private let statsMagic = UInt32(0xC0FFEEE1)

    private static var centralRestoreIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "SpotifyDisplay") + ".bleCentral"
    }

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.centralRestoreIdentifier]
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillTerminate),
            name: UIApplication.willTerminateNotification, object: nil
        )
    }

    /// The app is being closed (swiped away while it was still running): drop the link ourselves.
    /// Left to iOS, the link sometimes stayed up for a while, so the keychain kept the last cover
    /// instead of going back to its Bluetooth screen (owner, 2026-11-23). iOS gives no such call when
    /// it kills an app it had already suspended; then the board waits for iOS to close the link.
    @objc private func appWillTerminate() {
        guard let p = peripheral else { return }
        central.cancelPeripheralConnection(p)
    }

    /// Background time is counted, not on/off. On a skip the cancelled `processTrack` exits while the
    /// next one is already running; with a single on/off task the old one's exit ended the new
    /// one's background time, iOS suspended the app mid-transfer, and the board was left with a few
    /// rows of the new song over the old picture. Every `hold` needs exactly one `release`.
    private var transferBackgroundHolds = 0

    /// Keeps the app running in the background until the matching `releaseTransferBackgroundTime()`.
    /// `SpotifyManager` takes one *before* launching a send task, so there is no gap between its own
    /// poll's background time ending and `processTrack` starting.
    func holdTransferBackgroundTime() {
        transferBackgroundHolds += 1
        guard transferBackgroundTaskID == .invalid else { return }
        transferBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "BLESpotifyArtTransfer") { [weak self] in
            // iOS is out of patience: end now regardless of holds (it kills the app otherwise).
            Task { @MainActor in
                guard let self else { return }
                self.transferBackgroundHolds = 0
                self.endTransferBackgroundTask()
            }
        }
    }

    func releaseTransferBackgroundTime() {
        guard transferBackgroundHolds > 0 else { return }
        transferBackgroundHolds -= 1
        if transferBackgroundHolds == 0 { endTransferBackgroundTask() }
    }

    private func endTransferBackgroundTask() {
        guard transferBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(transferBackgroundTaskID)
        transferBackgroundTaskID = .invalid
    }

    private func cancelImageSuccessTimeoutTask() {
        transferTimeoutGen &+= 1
        let t = imageSuccessTimeoutTask
        imageSuccessTimeoutTask = nil
        t?.cancel()
    }

    /// Shared path for a live connection (fresh connect or state restoration while already connected).
    private func enterConnectedStateAndDiscover(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        if !isConnected {
            connectedAt = Date()
            boardScreenUp()
        }
        isConnected = true
        everConnected = true
        sdCacheEntryCount = nil
        sdCacheCountLoading = true
        sawReady = false
        readyEpochCommittedForConnection = false
        statusMessage = "Discovering services…"
        peripheral.discoverServices([serviceUUID])
    }

    func startScanning() {
        guard central.state == .poweredOn, !boxForgotten else { return }
        statusMessage = "Scanning for Spotify Display…"
        central.scanForPeripherals(withServices: [serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    /// Cache-only check (same 20-byte packet as Python). On a hit the board draws the cover.
    /// `newSong`: the cover was saved ahead by the queue prefetch and never drawn, so on a hit the board's
    /// LED flashes blue / orange instead of blue (since 2026-11-23). Older boards get the plain check.
    func checkCacheHit(cacheKey: Data, newSong: Bool = false, afterSend: (() -> Void)? = nil) async throws -> Bool {
        let magic = newSong && boardSupportsNewSong ? cacheNewSongMagic : cacheMagic
        return try await sendCacheQuery(magic: magic, cacheKey: cacheKey, afterSend: afterSend)
    }

    /// Normal check (`cacheMagic`, draws on a hit) or prefetch probe (`cacheProbeMagic`, never draws).
    /// Both are answered with one byte on the Cache characteristic, so both count as an owed reply.
    /// `afterSend` runs right after the query's write is queued (before its reply), for writes that may follow it.
    private func sendCacheQuery(magic: UInt32, cacheKey: Data, afterSend: (() -> Void)? = nil) async throws -> Bool {
        try ensureGattReady()
        guard let p = peripheral, let c = cacheChar else { throw SpotifyDisplayError.notConnected }

        cacheContinuation?.resume(throwing: CancellationError())
        cacheContinuation = nil

        var packet = Data()
        withUnsafeBytes(of: magic.littleEndian) { packet.append(contentsOf: $0) }
        packet.append(cacheKey)
        log("tx      cache \(magic == cacheProbeMagic ? "probe" : (magic == cacheNewSongMagic ? "check (new song)" : "check")) key=\(cacheKey.prefix(4).map { String(format: "%02x", $0) }.joined())…", kind: .tx)

        cacheCheckGen &+= 1
        let myGen = cacheCheckGen
        return try await withCheckedThrowingContinuation { cont in
            self.cacheContinuation = cont
            Task { @MainActor in
                // On a hit the firmware loads from SD and runs the full transition before replying;
                // per-pixel transitions can take several seconds.
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard self.cacheCheckGen == myGen, let pending = self.cacheContinuation else { return }
                self.cacheContinuation = nil
                pending.resume(throwing: SpotifyDisplayError.bleTimeout)
            }
            self.cacheReplyOwed = true
            writeAcked(packet, for: c, on: p)
            afterSend?()
        }
    }

    /// Waits until the board has answered every cache check and finished every image this app sent,
    /// or until `boardIdleTimeoutNs` passes (then assumes the reply was lost and stops waiting).
    private func waitForBoardIdle() async {
        guard cacheReplyOwed || imageAckOwed else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            boardIdleWaiters.append(c)
            boardIdleGen &+= 1
            let myGen = boardIdleGen
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: self.boardIdleTimeoutNs)
                guard self.boardIdleGen == myGen, !self.boardIdleWaiters.isEmpty else { return }
                self.cacheReplyOwed = false
                self.imageAckOwed = false
                self.resumeBoardIdleWaitersIfIdle()
            }
        }
    }

    private func resumeBoardIdleWaitersIfIdle() {
        guard !cacheReplyOwed, !imageAckOwed, !boardIdleWaiters.isEmpty else { return }
        let waiters = boardIdleWaiters
        boardIdleWaiters.removeAll()
        boardIdleGen &+= 1
        for w in waiters { w.resume() }
    }

    /// Aborts in-flight album download and BLE chunk loop. Next `processTrack` uses a fresh epoch; send a new image header on the next transfer so the ESP32 can resync if the previous send was partial.
    func cancelOngoingTransfer() {
        transferEpoch += 1
        cancelImageSuccessTimeoutTask()
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        cacheContinuation?.resume(throwing: CancellationError())
        cacheContinuation = nil
        transferContinuation?.resume(throwing: CancellationError())
        transferContinuation = nil
        cacheRenderContinuation?.resume(throwing: CancellationError())
        cacheRenderContinuation = nil
        awaitingCacheRenderConfirm = false
        cacheRenderConfirmed = false
        // Wake a chunk loop parked on the write window so it sees the new epoch and exits.
        writeDrainContinuation?.resume()
        writeDrainContinuation = nil
        // Deliberately NOT clearing cacheReplyOwed / imageAckOwed: the board still sends those replies.
        if isTransferring {
            isTransferring = false
            transferProgress = 0
        }
    }

    private func ensureTransferEpoch(_ epochAtStart: UInt64) throws {
        if epochAtStart != transferEpoch {
            throw CancellationError()
        }
    }

    /// All-time totals (Settings > Lifetime stats), saved after every finished transfer.
    @Published private(set) var lifetime = LifetimeStats.load()

    func resetLifetimeStats() {
        lifetime = LifetimeStats()
        lifetime.save()
    }

    private func appendLog(_ entry: TransferLogEntry) {
        var entry = entry
        if !entry.cacheHit, entry.bytes == nil {
            entry.bytes = lastTransferBytes
            entry.airMs = lastTransferAirMs
        }
        lastTransferBytes = nil
        lastTransferAirMs = nil
        // 1.42: the board's step times arrive just before its reply, so the latest belong to this entry
        // (only when the kind matches: a hit's times never land on a fresh send's row, or the other way).
        if let times = lastBoardTimes, times.hit == entry.cacheHit, entry.boardTimes == nil {
            entry.boardTimes = times.values
        }
        lastBoardTimes = nil
        entry.background = UIApplication.shared.applicationState != .active
        lifetime.record(entry)
        lifetime.save()
        transferLog.append(entry)
        if transferLog.count > maxLogEntries {
            transferLog.removeFirst(transferLog.count - maxLogEntries)
        }
    }

    /// A 96 px JPEG of a sent picture, for its transfer-log row.
    static func logThumb(_ jpeg: Data) -> Data? {
        guard let image = UIImage(data: jpeg) else { return nil }
        let side: CGFloat = 96
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return small.jpegData(compressionQuality: 0.75)
    }

    private func setLivePhase(_ text: String?) {
        if let text, text != currentLivePhase { log("phase   \(text)", kind: .info) }
        currentLivePhase = text
    }

    /// Appends one line to the Live tab's terminal.
    func log(_ text: String, kind: LogLine.Kind) {
        eventLog.append(LogLine(kind: kind, text: text))
        if eventLog.count > maxLogLines {
            eventLog.removeFirst(eventLog.count - maxLogLines)
        }
    }

    /// Sends the person's enabled-transitions list to the board (BLE_PROTOCOL 1.12). Normally only
    /// boards that announced `CAPS:transitions` get it. `beforeCaps`: send anyway (right after READY,
    /// before the first cover is drawn and before the stats reply that carries `CAPS:` can arrive);
    /// older firmware just logs "Bad magic" and ignores it. The board never replies to this write, so
    /// it is not an owed cache reply.
    func applyTransitionPrefs(beforeCaps: Bool = false) {
        guard boardSupportsTransitionMask || beforeCaps, isConnected, let p = peripheral, let c = cacheChar else { return }
        let mask = TransitionPrefs.currentMask
        var packet = Data()
        withUnsafeBytes(of: transitionMaskMagic.littleEndian) { packet.append(contentsOf: $0) }
        // 1.13: low 64 bits, then the high 64 (bit 127 set) in what 1.12 called padding.
        withUnsafeBytes(of: mask.lo.littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: mask.hi.littleEndian) { packet.append(contentsOf: $0) }
        writeAcked(packet, for: c, on: p)
        sentTransitionMask = mask
        let on = TransitionCatalog.all.filter { mask.contains($0.id) }.count
        log("tx      transition mask: \(on) of \(TransitionCatalog.all.count) on", kind: .tx)
        applyTransitionSpeeds()
    }

    /// BLE_PROTOCOL 1.32: the phone's time (Unix seconds + UTC offset) so the board dates its SD files; it has
    /// no clock and starts at 1980 on every boot. Sent on every connect, to any board: firmware before 1.32
    /// logs "Bad magic" and ignores it. No reply.
    private func sendClock() {
        guard isConnected, let p = peripheral, let c = cacheChar else { return }
        let now = Date()
        var packet = Data()
        withUnsafeBytes(of: clockMagic.littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(clamping: Int(now.timeIntervalSince1970)).littleEndian) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(TimeZone.current.secondsFromGMT(for: now)).littleEndian) { packet.append(contentsOf: $0) }
        packet.append(Data(count: 8))
        writeAcked(packet, for: c, on: p)
        log("tx      clock \(Int(now.timeIntervalSince1970)), UTC offset \(TimeZone.current.secondsFromGMT(for: now) / 60) min", kind: .tx)
    }

    /// Sends the per-transition speeds and the random-speed switch (BLE_PROTOCOL 1.14). Only to boards
    /// that announced `CAPS:speeds`: older firmware expects 20-byte cache writes. No reply.
    func applyTransitionSpeeds() {
        guard boardSupportsSpeeds, isConnected, let p = peripheral, let c = cacheChar else { return }
        let speeds = TransitionSpeeds.current
        let random = TransitionSpeeds.randomOn
        let slots = boardSupports128 ? TransitionSpeeds.slots128 : TransitionSpeeds.slots
        writeAcked(TransitionSpeeds.packet(speeds: speeds, random: random, slots: slots), for: c, on: p)
        log("tx      transition speeds: \(speeds.count) custom, random \(random ? "on 0.4-1.3x" : "off"), \(slots) slots", kind: .tx)
    }

    /// Chooses the transition for the draw the app is about to ask for, and tells the board (owner,
    /// 2026-11-23: "make sure it only does the selected transitions"). The board's own random pick
    /// only follows the mask it last received, and switched-off transitions kept slipping through
    /// (VHS Glitch, Random Bars), so the app is now the one that picks:
    /// - cache hits and photos: the one-shot next-draw write (BLE_PROTOCOL 1.16, `CAPS:next`);
    /// - fresh song sends: the image header's transition byte as well (`chosenTransition`).
    /// The pick is a shuffle bag over the switched-on transitions (each once per round, never the
    /// same twice in a row). Everything switched off: nothing is sent and the board cuts. The mask is
    /// still kept current as the fallback for firmware without `CAPS:next`. Same characteristic,
    /// `.withResponse`: the board stores both before it sees the draw request.
    private func prepareDrawTransition() {
        // Sent even before `CAPS:` (or `READY`) arrived: until the board has our mask it picks from
        // every transition. Old firmware just ignores the unknown magic.
        if sentTransitionMask != TransitionPrefs.currentMask { applyTransitionPrefs(beforeCaps: true) }
        flipNextDraw = false
        chosenTransition = pickTransition().map { UInt8($0) }
        sendChosenTransition()
    }

    /// Writes `chosenTransition` as the board's one-shot for its next draw (no-op without one). Sent
    /// even before the board's `CAPS:` reply arrives, so the first cover after a connect is covered
    /// too; firmware without `CAPS:next` logs "Bad magic" and ignores it (then the mask decides).
    /// Also called again right before a photo's image header, so the one-shot can't expire (15 s).
    private func sendChosenTransition() {
        guard let chosen = chosenTransition, isConnected, let p = peripheral, let c = cacheChar else { return }
        var packet = Data()
        withUnsafeBytes(of: nextTransitionMagic.littleEndian) { packet.append(contentsOf: $0) }
        packet.append(chosen)
        packet.append(Data(count: 15))
        writeAcked(packet, for: c, on: p)
        let name = TransitionCatalog.info(id: Int(chosen))?.name ?? "#\(chosen)"
        log("tx      next draw: \(name)", kind: .tx)
    }

    /// Shuffle bag over the switched-on transitions; nil when none is on.
    private func pickTransition() -> Int? {
        let mask = TransitionPrefs.currentMask
        // Every transition switched on in the app, and nothing else (the catalog lists every live
        // transition; retired slots are never in it). A board that said `CAPS:` without `t128`
        // only has indices 0-51.
        let boardHasAll = boardSupports128 || !boardSupportsTransitionMask
        let on = TransitionCatalog.all.map(\.id).filter { mask.contains($0) && (boardHasAll || $0 < 52) }
        guard !on.isEmpty else { return nil }
        var candidates = on.filter { !transitionBagUsed.contains($0) && $0 != lastPickedTransition }
        if candidates.isEmpty {
            transitionBagUsed.removeAll()  // round used up: start a new one
            candidates = on.filter { $0 != lastPickedTransition }
        }
        if candidates.isEmpty { candidates = on }  // only one is on
        guard let pick = candidates.randomElement() else { return nil }
        transitionBagUsed.insert(pick)
        lastPickedTransition = pick
        return pick
    }

    /// Photo upload is over (or failed before the board drew it): let Spotify drive the display again.
    /// The caller asks `SpotifyManager.requestResync` afterwards to redraw the current song.
    func endPhotoHold() {
        guard photoHold else { return }
        photoHold = false
        photoHoldIsStartup = false
        log("photo   released, Spotify resumes", kind: .info)
    }

    /// The last photo converted for the keychain (cache-key source, RGB565 frame), so showing the same
    /// photo again skips the dithering.
    private var photoFrameCache: (key: String, frame: Data)?
    /// The song cover (JPEG) that was up when a photo replaced it, and its track. Going back to that
    /// song shows it again the moment the board confirms, instead of after a new download.
    private var artBehindPhoto: (trackId: String, art: Data)?

    /// Shows a user photo on the display. `jpeg` is already cropped square. Spotify sends stay paused
    /// (`photoHold`) until `endPhotoHold()`. Since 2026-11-22 a photo is saved on the keychain's card
    /// under its own key (its bytes' hash) like a cover: the first show is a normal transfer, every
    /// later show (album -> photo swap) is a cache hit drawn from the card, about a second.
    /// `startupPicture`: the automatic picture shown on connect (see `photoHoldIsStartup`).
    func sendPhoto(jpeg: Data, startupPicture: Bool = false) async throws {
        guard boardSupportsTransitionMask else {
            throw SpotifyDisplayError.bleTransferRejected("This display's firmware is too old for photo upload. Flash the latest firmware.")
        }
        lastPhotoJPEG = jpeg
        lastPictureIsGIF = false  // a cover tap now brings this photo back, not the last GIF
        holdTransferBackgroundTime()
        defer { releaseTransferBackgroundTime() }
        let hadHold = photoHold
        if !hadHold, let id = lastConfirmedTrackId, let art = currentAlbumArt {
            artBehindPhoto = (id, art)
        }
        photoHold = true
        playingAnimation = nil  // a GIF on the cover gives way to the picture coming
        photoHoldIsStartup = startupPicture
        cancelOngoingTransfer()
        if cacheReplyOwed || imageAckOwed { await waitForBoardIdle() }
        prepareDrawTransition()
        popupForNextDraw = nil
        trackForNextDraw = nil
        checkIsSavedAhead = false
        boardLight = .off
        loadingSince = nil

        sendStageGen &+= 1
        let myStageGen = sendStageGen
        defer { if sendStageGen == myStageGen { sendStage = .idle } }
        let epochAtStart = transferEpoch
        let totalStart = CFAbsoluteTimeGetCurrent()
        let keySource = String.photoCacheKeySource(jpeg: jpeg)
        let cacheKey = keySource.md5Digest
        do {
            // The view takes the new picture when the stage goes back to idle with a new log entry.
            sendStage = .preparingFresh
            currentAlbumArt = jpeg
            // Converted once per photo; a re-show reuses it (and it overlaps the cache check).
            let cachedFrame = photoFrameCache?.key == keySource ? photoFrameCache?.frame : nil
            let frameTask = Task<Data?, Never> {
                if let cachedFrame { return cachedFrame }
                return try? await Task.detached(priority: .userInitiated) {
                    try ImageProcessor.convertToRGB565(imageData: jpeg)
                }.value
            }

            // 1) Already on the card: the board draws it from SD.
            setLivePhase("photo: cache check…")
            let checkStart = CFAbsoluteTimeGetCurrent()
            awaitingCacheRenderConfirm = true
            cacheRenderConfirmed = false
            noteDrawRequest(.cacheCheck(frameTask))
            let hitDrawGen = drawRequestGen
            var hit = false
            do {
                hit = try await checkCacheHit(cacheKey: cacheKey)
            } catch {
                awaitingCacheRenderConfirm = false
                cacheRenderConfirmed = false
                throw error
            }
            let checkMs = ms(since: checkStart)
            try ensureTransferEpoch(epochAtStart)
            if hit {
                do {
                    try await awaitCacheRenderConfirmation()
                    Task { @MainActor in
                        if let frame = await frameTask.value, self.drawRequestGen == hitDrawGen {
                            self.boardFrame = frame
                            self.photoFrameCache = (keySource, frame)
                        }
                    }
                    let totalMs = ms(since: totalStart)
                    lastTransferResult = "Photo from cache  \(secondsLabel(fromMs: totalMs))"
                    boardAckStatus = "Board ACK: photo (cache hit)"
                    // A cache hit like a song's, so the app says "cached", not "sent fresh" (owner,
                    // 2026-11-23). NowPlayingView accepts photo entries as a finished send either way.
                    appendLog(TransferLogEntry(
                        cacheHit: true, transitionName: lastTransitionName, cacheCheckMs: checkMs,
                        downloadMs: nil, convertMs: nil, uploadMs: 0,
                        totalMs: totalMs, outcome: "photo", thumbJPEG: Self.logThumb(jpeg)
                    ))
                    ShownCovers.shared.recordPicture(kind: .photo, cacheKey: cacheKey, thumbJPEG: jpeg, log: transferLog.last)
                    setLivePhase("last: photo from cache \(secondsLabel(fromMs: totalMs))")
                    return
                } catch {
                    setLivePhase("photo: cache render failed, sending…")
                }
            }
            awaitingCacheRenderConfirm = false
            cacheRenderConfirmed = false
            boardLight = .new  // the board went orange with its miss reply
            if loadingSince == nil { loadingSince = Date() }

            // 2) First show (or the card lost it): send it, and the board saves it under the key.
            setLivePhase("photo: dithering…")
            let convertStart = CFAbsoluteTimeGetCurrent()
            guard let rgb565 = await frameTask.value, rgb565.count == imagePayloadBytes else {
                throw SpotifyDisplayError.conversionFailed
            }
            photoFrameCache = (keySource, rgb565)
            let convertMs = ms(since: convertStart)
            try ensureTransferEpoch(epochAtStart)

            let uploadStart = CFAbsoluteTimeGetCurrent()
            setLivePhase("photo: sending BLE…")
            _ = try await sendRGB565(rgb565, epochAtStart: epochAtStart)
            let uploadMs = ms(since: uploadStart)
            let totalMs = ms(since: totalStart)
            lastTransferResult = "Photo shown  \(secondsLabel(fromMs: totalMs))"
            boardAckStatus = "Board ACK: photo shown (saved for next time)"
            appendLog(TransferLogEntry(
                cacheHit: false, transitionName: lastTransitionName, cacheCheckMs: checkMs,
                downloadMs: nil, convertMs: convertMs, uploadMs: uploadMs,
                totalMs: totalMs, outcome: "photo", thumbJPEG: Self.logThumb(jpeg)
            ))
            // The board saves every photo on its card (under `cacheKey`) before it ACKs.
            ShownCovers.shared.recordPicture(kind: .photo, cacheKey: cacheKey, thumbJPEG: jpeg, log: transferLog.last)
            setLivePhase("last: photo \(secondsLabel(fromMs: totalMs))")
        } catch {
            if !hadHold {
                photoHold = false
                photoHoldIsStartup = false
            }
            throw error
        }
    }

    /// Clears top status badges so stale transfer state is hidden while the next track prepares.
    func clearTopTransferStatus() {
        lastTransferResult = nil
        boardAckStatus = nil
        lastTransitionName = nil
    }

    private func ms(since start: CFAbsoluteTime) -> Int {
        Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private func secondsLabel(fromMs ms: Int) -> String {
        String(format: "%.1fs", Double(ms) / 1000.0)
    }

    /// Parallel download + cache check (like desktop script), then send on miss.
    /// `imageURLs` is ordered by preference; only the first two are attempted.
    func processTrack(imageURLs: [String], albumId: String?, trackId: String) async throws {
        holdTransferBackgroundTime()
        defer { releaseTransferBackgroundTime() }
        sendStageGen &+= 1
        let myStageGen = sendStageGen
        sendStage = .checking
        defer {
            if sendStageGen == myStageGen { sendStage = .idle }
        }
        setLivePhase("cache check + downloading…")
        boardAckStatus = "Sending…"

        let totalStart = CFAbsoluteTimeGetCurrent()
        let epochAtStart = transferEpoch
        try ensureTransferEpoch(epochAtStart)
        guard let primaryURL = imageURLs.first else { throw SpotifyDisplayError.conversionFailed }

        // Start download + cache check in parallel.
        let downloadStart = CFAbsoluteTimeGetCurrent()
        let download = Task { try await self.fetchAlbumArtData(urlCandidates: imageURLs) }
        activeDownloadTask = download
        // The cover as the board will show it: the frame to send on a miss, and on a hit the
        // same bytes as the SD copy (for the transition mirror and `boardFrame`). Converting as soon
        // as the download lands overlaps it with the cache check. A cover this phone converted before
        // comes straight off disk (`FrameCache`), so on a hit the mirror has it when the board starts.
        let cacheKeySource = String.cacheKeySource(albumId: albumId, imageURL: primaryURL)
        let storedFrame = FrameCache.load(cacheKeySource)
        let frameTask = Task<Data?, Never> {
            if let storedFrame { return storedFrame }
            guard let data = try? await download.value else { return nil }
            let frame = try? await Task.detached(priority: .userInitiated) {
                try ImageProcessor.convertToRGB565(imageData: data)
            }.value
            if let frame { FrameCache.save(frame, for: cacheKeySource) }
            return frame
        }

        // After a skip the board may still owe the previous song's cache reply or image ACK.
        // Asking now would get that old answer back as this song's; wait it out (download keeps going).
        if cacheReplyOwed || imageAckOwed {
            setLivePhase("waiting for display…")
            await waitForBoardIdle()
        }
        do {
            try ensureTransferEpoch(epochAtStart)
        } catch {
            download.cancel()
            throw error
        }

        let cacheCheckStart = CFAbsoluteTimeGetCurrent()
        setLivePhase("cache check + downloading…")
        let cacheHit: Bool
        let cacheKey = cacheKeySource.md5Digest
        // BLE 1.37: words that stay (Aa, or Song details open) go ahead with HOLD, so they arrive with the cover
        // (before the cache check's write). Timed words (1.38) only start 1.3 s after the cover, so they go right
        // after the cache check instead: up to 15 packets with response no longer hold up every song change
        // (owner, 2026-12-08: "get caches and new songs ... to send even faster").
        // (Awaits the download only in Album cover mode when the cover's colours are not known yet.)
        let wordsAhead = songTextOn || songTextPreviewing
        if wordsAhead {
            await preSendSongText(trackId: trackId, cacheKey: cacheKey, artDownload: download)
            do {
                try ensureTransferEpoch(epochAtStart)
            } catch {
                download.cancel()
                throw error
            }
        }
        let wordsAfterCheck: (() -> Void)? = wordsAhead ? nil : { [weak self] in
            Task { @MainActor in
                guard let self, self.transferEpoch == epochAtStart else { return }
                await self.preSendSongText(trackId: trackId, cacheKey: cacheKey, artDownload: download)
            }
        }
        // Pop-up words: never played = "cache" + "new" on a hit, played before = "cache"; a miss (fresh
        // send) is "new" (set further down).
        let newToPerson = !playedTrackSet.contains(trackId)
        // Light: only a cover the queue prefetch saved ahead flashes blue / orange; the board learns it
        // from the new-song magic (BLE_PROTOCOL 1.17, now meaning "saved ahead").
        let savedAhead = prefetchedKeySources.contains(cacheKeySource)
        checkIsSavedAhead = savedAhead
        boardLight = .off
        loadingSince = nil
        popupForNextDraw = newToPerson ? .both : .cache
        trackForNextDraw = trackId
        prepareDrawTransition()
        awaitingCacheRenderConfirm = true
        cacheRenderConfirmed = false
        noteDrawRequest(.cacheCheck(frameTask))
        let hitDrawGen = drawRequestGen
        do {
            cacheHit = try await checkCacheHit(cacheKey: cacheKey, newSong: savedAhead, afterSend: wordsAfterCheck)
        } catch {
            awaitingCacheRenderConfirm = false
            cacheRenderConfirmed = false
            download.cancel()
            activeDownloadTask = nil
            throw error
        }
        let cacheCheckMs = ms(since: cacheCheckStart)
        setLivePhase("cache \(secondsLabel(fromMs: cacheCheckMs))")

        try ensureTransferEpoch(epochAtStart)

        if cacheHit {
            do {
                try await awaitCacheRenderConfirmation()
                // Cache hit confirmed — finish download in background for app preview only.
                let previewDownload = download
                activeDownloadTask = nil
                if let behind = artBehindPhoto, behind.trackId == trackId {
                    // Back from a photo to the same song: its cover is already here, no download wait.
                    currentAlbumArt = behind.art
                } else {
                    let tGenAtHit = transitionStartGen
                    Task { @MainActor in
                        guard let data = try? await previewDownload.value else { return }
                        // The board shows this cover until its next transition starts, so the app shows it
                        // too, even after a skip. (Dropping it whenever a newer track had started left the
                        // app on the song before, which then flashed before the next cover.) Not while a
                        // fresh send holds its own picture as `currentAlbumArt`.
                        if self.sendStageGen == myStageGen
                            || (self.transitionStartGen == tGenAtHit && self.sendStage != .preparingFresh) {
                            self.currentAlbumArt = data
                        }
                    }
                }
                artBehindPhoto = nil
                Task { @MainActor in
                    if let frame = await frameTask.value, self.drawRequestGen == hitDrawGen {
                        self.boardFrame = frame
                    }
                }
                statusMessage = "Loaded from SD cache"
                let totalMs = ms(since: totalStart)
                setLivePhase("cache hit \(secondsLabel(fromMs: totalMs))")
                lastTransferResult = "Cache hit  \(secondsLabel(fromMs: totalMs))"
                boardAckStatus = "Board ACK: cache hit"
                lastConfirmedCacheKey = cacheKey
                lastConfirmedTrackId = trackId
                songTextCoverConfirmed()
                let wasPrefetched = prefetchedKeySources.remove(cacheKeySource) != nil
                // First song from this album: "new", although its cover came off the card.
                let firstShow = newToPerson
                appendLog(TransferLogEntry(
                    cacheHit: true, transitionName: lastTransitionName, cacheCheckMs: cacheCheckMs,
                    downloadMs: nil, convertMs: nil, uploadMs: 0,
                    totalMs: totalMs, outcome: "cache hit",
                    prefetched: wasPrefetched ? true : nil,
                    firstShow: firstShow ? true : nil,
                    thumbID: trackId
                ))
                setLivePhase("last: cache hit \(secondsLabel(fromMs: totalMs))")
                return
            } catch {
                // Cache render confirmation failed — fall through to fresh BLE send.
                setLivePhase("cache render failed, sending fresh…")
            }
        }
        awaitingCacheRenderConfirm = false
        cacheRenderConfirmed = false
        // Fresh send: the board went orange with its miss reply; "new" when it turns green.
        boardLight = .new
        if loadingSince == nil { loadingSince = Date() }
        popupForNextDraw = .new

        let data: Data
        setLivePhase("waiting download…")
        do {
            data = try await download.value
        } catch {
            activeDownloadTask = nil
            throw error
        }
        activeDownloadTask = nil
        let downloadMs = ms(since: downloadStart)
        setLivePhase("download \(secondsLabel(fromMs: downloadMs))")

        try ensureTransferEpoch(epochAtStart)

        // Set before the art so the preview sees "fresh send coming" when the new cover lands.
        sendStage = .preparingFresh
        currentAlbumArt = data

        statusMessage = "Processing image…"
        setLivePhase("dithering…")
        let convertStart = CFAbsoluteTimeGetCurrent()
        // Usually done already: it started when the download finished (see `frameTask`).
        let converted = await frameTask.value
        let convertMs = ms(since: convertStart)
        setLivePhase("dither \(secondsLabel(fromMs: convertMs))")
        try ensureTransferEpoch(epochAtStart)

        guard let rgb565 = converted, rgb565.count == imagePayloadBytes else {
            throw SpotifyDisplayError.conversionFailed
        }

        let uploadStart = CFAbsoluteTimeGetCurrent()
        setLivePhase("sending BLE…")
        let wireBytes = try await sendRGB565(rgb565, epochAtStart: epochAtStart)
        let uploadMs = ms(since: uploadStart)
        let wireLabel = "\(wireBytes / 1024) KB" + (wireBytes < rgb565.count
            ? String(format: ", %.1f×", Double(rgb565.count) / Double(wireBytes)) : "")
        setLivePhase("sent \(wireLabel) in \(secondsLabel(fromMs: uploadMs))")

        let totalMs = ms(since: totalStart)
        setLivePhase("done \(secondsLabel(fromMs: totalMs))")
        lastTransferResult = "Sent new  \(secondsLabel(fromMs: totalMs)) (dl \(secondsLabel(fromMs: downloadMs)), \(wireLabel))"
        boardAckStatus = "Board ACK: image sent"
        lastConfirmedCacheKey = cacheKey
        lastConfirmedTrackId = trackId
        songTextCoverConfirmed()
        markTrackPlayed(trackId)
        appendLog(TransferLogEntry(
            cacheHit: false, transitionName: lastTransitionName, cacheCheckMs: cacheCheckMs,
            downloadMs: downloadMs, convertMs: convertMs, uploadMs: uploadMs,
            totalMs: totalMs, outcome: "ok", thumbID: trackId
        ))
        setLivePhase("last: done \(secondsLabel(fromMs: totalMs))")
    }

    private static let artDownloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private func fetchAlbumArtData(urlCandidates: [String]) async throws -> Data {
        var firstError: Error?
        for candidate in urlCandidates.prefix(2) {
            guard let url = URL(string: candidate) else { continue }
            do {
                let (data, response) = try await Self.artDownloadSession.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                guard UIImage(data: data) != nil else {
                    throw SpotifyDisplayError.conversionFailed
                }
                return data
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? SpotifyDisplayError.conversionFailed
    }

    private func awaitCacheRenderConfirmation() async throws {
        if cacheRenderConfirmed {
            awaitingCacheRenderConfirm = false
            cacheRenderConfirmed = false
            return
        }
        cacheRenderGen &+= 1
        let myGen = cacheRenderGen
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.cacheRenderContinuation = cont
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard self.cacheRenderGen == myGen, let pending = self.cacheRenderContinuation else { return }
                self.cacheRenderContinuation = nil
                self.awaitingCacheRenderConfirm = false
                self.cacheRenderConfirmed = false
                pending.resume(throwing: SpotifyDisplayError.bleTransferRejected("ERROR: Cache render confirmation missing"))
            }
        }
        awaitingCacheRenderConfirm = false
        cacheRenderConfirmed = false
    }

    /// `storeOnly` (prefetch): the board saves the frame to SD without drawing it, and this call leaves
    /// every piece of UI state (progress, status text, live phase) alone.
    /// Returns the bytes that went over the air (smaller than `rgb565` when sent compressed).
    @discardableResult
    func sendRGB565(_ rgb565: Data, epochAtStart: UInt64, storeOnly: Bool = false, displayOnly: Bool = false) async throws -> Int {
        try ensureTransferEpoch(epochAtStart)
        try ensureGattReady()
        guard let p = peripheral, let img = imageChar else { throw SpotifyDisplayError.notConnected }

        awaitingImageComplete = true
        defer { awaitingImageComplete = false }

        transferContinuation?.resume(throwing: CancellationError())
        transferContinuation = nil

        try ensureTransferEpoch(epochAtStart)

        // BLE_PROTOCOL 1.27: send the cover's JPEG when the board decodes JPEG and this frame has one
        // (`ImageProcessor` made the frame from it, exactly as the board will). Else 1.11 deflate.
        var packed: Data?
        var packedFormat = deflateFormat
        if boardSupportsJPEG, let jpeg = JPEGSidecar.jpeg(for: rgb565), jpeg.count < rgb565.count {
            packed = jpeg
            packedFormat = jpegFormat
        }
        if packed == nil, boardSupportsDeflate {
            let raw = rgb565
            packed = await Task.detached(priority: .userInitiated) { ImageProcessor.deflateRaw(raw) }.value
            if let pk = packed, Double(pk.count) > Double(rgb565.count) * minDeflateSaving { packed = nil }
            try ensureTransferEpoch(epochAtStart)
        }
        let payload = packed ?? rgb565

        // A frame the board will draw (not a prefetch): its TRANSITION_START will be for these bytes.
        var myDrawGen: UInt64 = 0
        if !storeOnly {
            noteDrawRequest(.image(rgb565))
            myDrawGen = drawRequestGen
        }

        var header = Data()
        // 0xFE store-only; 0xFD display-only (photo: its transition is the one-shot, refreshed here);
        // a song frame carries the app's chosen transition (`prepareDrawTransition`), or 0xFF (the
        // board's own pick, which then cuts when everything is off).
        if displayOnly { sendChosenTransition() }
        let songTransition: UInt8 = chosenTransition ?? 0xFF
        header.append(storeOnly ? storeOnlyTransition : (displayOnly ? displayOnlyTransition : songTransition))
        if packed != nil {
            header.append(packedFormat)
            withUnsafeBytes(of: UInt32(imagePayloadBytes).littleEndian) { header.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(payload.count).littleEndian) { header.append(contentsOf: $0) }
        } else {
            withUnsafeBytes(of: UInt32(imagePayloadBytes).littleEndian) { header.append(contentsOf: $0) }
        }
        if !storeOnly {
            log("tx      image header (\(displayOnly ? "photo, no SD save" : (chosenTransition == nil ? "board's pick" : "chosen transition"))), \(payload.count / 1024) KB\(packed == nil ? " raw" : (packedFormat == jpegFormat ? " jpeg" : " deflated"))", kind: .tx)
        }
        try await writeTransfer(header: header, payload: payload, peripheral: p, characteristic: img,
                                epochAtStart: epochAtStart, showProgress: !storeOnly)
        let total = payload.count

        try ensureTransferEpoch(epochAtStart)

        // The board ACKs only after its SD save. Re-read its count after every save (prefetches too) rather
        // than guessing +1 here: a guess drifted, since prefetches never re-read the board and a save can
        // overwrite a file the count already had. Photos (display-only) are not saved, so no re-read.
        if !displayOnly { scheduleSDCacheCountRefresh() }
        if storeOnly { return total }
        log("rx      image ACK", kind: .rx)
        if drawRequestGen == myDrawGen { boardFrame = rgb565 }

        isTransferring = false
        transferProgress = 0
        statusMessage = "Sent to display"
        setLivePhase("idle")
        return total
    }

    /// Re-reads the board's cover count shortly after a save. Calls in a burst (a prefetch run stores several
    /// frames in a row) share one read; a save that lands during the read schedules the next one.
    private func scheduleSDCacheCountRefresh() {
        guard countRefreshTask == nil else { return }
        countRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            countRefreshTask = nil
            guard isConnected else { return }
            try? await refreshSDCacheCount()
        }
    }

    /// Writes `header` (with response), then `payload` in MTU-sized chunks, then waits for the board's ACK
    /// (Image `0x01` / `SUCCESS`; an `ERROR:` fails it) for up to 8 s. Covers, photos and GIFs (1.25).
    private func writeTransfer(header: Data, payload: Data, peripheral p: CBPeripheral,
                               characteristic img: CBCharacteristic, epochAtStart: UInt64,
                               showProgress: Bool, ackTimeoutNs: UInt64 = 8_000_000_000) async throws {
        let storeOnly = !showProgress
        let airStart = CFAbsoluteTimeGetCurrent()
        drainWaits = 0
        drainFallbacks = 0
        ackedWrites = 0
        fastWrites = 0
        boardRxBytes = 0
        creditWakes = 0
        if l2capLink.isOpen {
            do {
                try await sendOverL2CAP(header: header, payload: payload, epochAtStart: epochAtStart,
                                        storeOnly: storeOnly, airStart: airStart)
                imageAckOwed = true
                try await awaitImageAck(ackTimeoutNs: ackTimeoutNs)
                return
            } catch L2CAPSendError.channelLost {
                // Still connected: send this frame again over GATT (its header resyncs the board).
                try ensureTransferEpoch(epochAtStart)
                log("info    L2CAP channel lost mid-transfer, resending over GATT", kind: .info)
            }
        }
        imageWriteAcksPending = 1
        writeAcked(header, for: img, on: p)

        try ensureTransferEpoch(epochAtStart)

        if !storeOnly {
            isTransferring = true
            transferProgress = 0
        }

        let total = payload.count
        var offset = 0
        let useWithoutResponse = img.properties.contains(.writeWithoutResponse)
        let mtuWR = p.maximumWriteValueLength(for: .withoutResponse)
        let writeChunkSize = useWithoutResponse
            ? min(chunkSize, mtuWR > 0 ? mtuWR : chunkSize)
            : chunkSize
        if writeChunkSize != lastWriteSize {
            lastWriteSize = writeChunkSize
            log("info    BLE writes of \(writeChunkSize) B (max without response \(mtuWR) B)", kind: .info)
        }
        lastTransferBytes = header.count + total
        if !storeOnly { transferTotalBytes = header.count + total }

        while offset < total {
            try ensureTransferEpoch(epochAtStart)
            // In the background iOS freezes the app between Bluetooth events, and writes without response
            // need the app awake to queue each next one (`peripheralIsReady` is unreliable): the app then
            // only ran on the board's heartbeat, ~1 KB/s (owner's tests, 2026-12-04). So in the background
            // hand iOS a whole batch of writes with response at once: iOS's Bluetooth daemon sends them one
            // after another by itself (about one per two 15 ms connection events, ~10 KB/s), frozen app or
            // not. The app waits for the batch's replies (a reply, or the next heartbeat, wakes it), then
            // queues the next batch, so a skip still stops the transfer within one batch. Same bytes to the
            // board (it takes both kinds of write), so not a protocol change.
            // Each round first fills iOS's write-without-response queue (several packets per connection
            // event), then adds ONE write with response: iOS sends writes in order, so its reply comes right
            // after the burst has gone and wakes the app for the next round. Topping the round up to 32
            // replied writes held the keychain at a flat 8 KB/s (owner's serial log, 2026-12-04): each
            // replied write takes ~2 connection events. When iOS takes no fast write at all, a few replied
            // writes keep it moving.
            if useWithoutResponse, UIApplication.shared.applicationState != .active {
                var burst = 0
                while offset < total, p.canSendWriteWithoutResponse, burst < 4 * Self.backgroundBatchWrites {
                    let end = min(offset + writeChunkSize, total)
                    p.writeValue(payload.subdata(in: offset..<end), for: img, type: .withoutResponse)
                    offset = end
                    burst += 1
                }
                fastWrites += burst
                // BLE_PROTOCOL 1.29: the board's next `RX:` notify wakes the app for the next round, as long
                // as at least one step of bytes is still on its way. Then no write with response at all:
                // those cost a round trip each. Otherwise (end of the payload, or iOS took nothing) fall
                // back to the replied write below.
                if boardSupportsRxCredit, offset - boardRxBytes >= Self.rxCreditStep {
                    if !storeOnly { transferProgress = Double(offset) / Double(total) }
                    let rxBefore = boardRxBytes
                    await awaitBoardProgress(epochAtStart: epochAtStart)
                    if boardRxBytes > rxBefore { creditWakes += 1 }
                    continue
                }
                var n = 0
                while offset < total, n < (burst > 0 ? 1 : 8) {
                    let end = min(offset + writeChunkSize, total)
                    writeAcked(payload.subdata(in: offset..<end), for: img, on: p)
                    offset = end
                    n += 1
                }
                imageWriteAcksPending += n
                ackedWrites += n
                if !storeOnly { transferProgress = Double(offset) / Double(total) }
                await awaitImageWriteAcks(epochAtStart: epochAtStart)
                continue
            }
            if useWithoutResponse {
                await awaitWriteWindow(peripheral: p, epochAtStart: epochAtStart)
            }
            try ensureTransferEpoch(epochAtStart)
            let end = min(offset + writeChunkSize, total)
            let chunk = payload.subdata(in: offset..<end)
            let wtype: CBCharacteristicWriteType = useWithoutResponse ? .withoutResponse : .withResponse
            if wtype == .withResponse { ackedWritesIssued &+= 1 }
            p.writeValue(chunk, for: img, type: wtype)
            offset = end
            if !storeOnly { transferProgress = Double(offset) / Double(total) }
            if !useWithoutResponse {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        try ensureTransferEpoch(epochAtStart)
        // Bluetooth only takes a few writes ahead, so the last one handed over is close to the last one sent.
        lastTransferAirMs = ms(since: airStart)
        log("info    \(header.count + total) B on air in \(lastTransferAirMs ?? 0) ms, \(writeChunkSize) B writes, waited \(drainWaits)x (\(drainFallbacks) missed ready), \(ackedWrites) acked + \(fastWrites) fast\(boardSupportsRxCredit ? ", \(creditWakes) board wakes" : "")\(UIApplication.shared.applicationState == .active ? "" : ", bg")", kind: .info)

        // Every byte is queued: the board will draw, save and ACK this frame even if we skip now.
        imageAckOwed = true
        try await awaitImageAck(ackTimeoutNs: ackTimeoutNs)
    }

    /// Waits for the board's ACK (Image notify 0x01 after draw and save, 0x02 = rejected), or times out.
    private func awaitImageAck(ackTimeoutNs: UInt64) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.transferContinuation = cont
            self.cancelImageSuccessTimeoutTask()
            self.transferTimeoutGen &+= 1
            let myGen = self.transferTimeoutGen
            self.imageSuccessTimeoutTask = Task { @MainActor in
                // Only clear the slot if it is still ours: a cancelled older task exiting here used to
                // nil out the newer task, which then could not be cancelled and fired against a later transfer.
                defer {
                    if self.transferTimeoutGen == myGen { self.imageSuccessTimeoutTask = nil }
                }
                do {
                    // Firmware ACKs after the whole frame is drawn (with its transition) and saved; typically <2 s.
                    try await Task.sleep(nanoseconds: ackTimeoutNs)
                } catch {
                    return
                }
                guard !Task.isCancelled, self.transferTimeoutGen == myGen else { return }
                if let c = self.transferContinuation {
                    self.transferContinuation = nil
                    c.resume(throwing: SpotifyDisplayError.bleTimeout)
                }
            }
        }


        cancelImageSuccessTimeoutTask()
    }

    /// Shows a GIF on the display (BLE_PROTOCOL 1.25, needs `CAPS:anim`): every frame in one deflated
    /// transfer, which the board keeps in memory (never on its card) and loops until something else is
    /// drawn. Like a photo, Spotify sends stay paused (`photoHold`) until `endPhotoHold()`.
    /// `startupPicture`: a starred GIF shown automatically on connect (see `photoHoldIsStartup`).
    func sendAnimation(_ animation: KeychainAnimation, startupPicture: Bool = false) async throws {
        try await showAnimation(animation, prepared: nil, replay: false, startupPicture: startupPicture)
    }

    /// Cover tap: the last GIF again. The board replays it from memory when it still has it (1.26, about a
    /// second); otherwise (power cycle, older firmware) it is sent again.
    func showLastAnimationAgain() async throws {
        guard let last = lastPreparedAnimation else { return }
        try await showAnimation(last.animation, prepared: last, replay: true, startupPicture: false)
    }

    private func showAnimation(_ animation: KeychainAnimation, prepared cached: PreparedAnimation?,
                               replay: Bool, startupPicture: Bool) async throws {
        guard boardSupportsAnimation else {
            throw SpotifyDisplayError.bleTransferRejected("This display's firmware is too old for GIFs. Flash the latest firmware.")
        }
        holdTransferBackgroundTime()
        defer { releaseTransferBackgroundTime() }
        let hadHold = photoHold
        if !hadHold, let id = lastConfirmedTrackId, let art = currentAlbumArt {
            artBehindPhoto = (id, art)
        }
        photoHold = true
        playingAnimation = nil  // a GIF on the cover gives way to the picture coming
        photoHoldIsStartup = startupPicture
        cancelOngoingTransfer()
        if cacheReplyOwed || imageAckOwed { await waitForBoardIdle() }
        prepareDrawTransition()
        popupForNextDraw = nil
        trackForNextDraw = nil
        checkIsSavedAhead = false
        boardLight = .off
        loadingSince = nil

        sendStageGen &+= 1
        let myStageGen = sendStageGen
        defer { if sendStageGen == myStageGen { sendStage = .idle } }
        let epochAtStart = transferEpoch
        let totalStart = CFAbsoluteTimeGetCurrent()
        do {
            // The view takes the poster when the stage goes back to idle with a new log entry.
            sendStage = .preparingFresh
            currentAlbumArt = animation.posterJPEG
            let convertStart = CFAbsoluteTimeGetCurrent()
            let prep: PreparedAnimation
            // 1.27: JPEG frames when the board takes them and this GIF has them; else 1.25 deflate.
            let useJPEG = boardSupportsAnimJPEG && animation.jpegFrames != nil
            // 1.28: only what changed between frames, when the board takes it.
            let useDelta = useJPEG && boardSupportsAnimDelta
            // 1.31: a full-size GIF goes only as JPEGs, to a board that plays them as they decode.
            if animation.side == 240, !(boardSupportsAnim240 && useJPEG) {
                throw SpotifyDisplayError.bleTransferRejected("Full-size GIFs need the latest keychain firmware. Flash it and try again.")
            }
            if let cached, cached.isJPEG == useJPEG, cached.isDelta == useDelta {
                prep = cached
            } else {
                setLivePhase("gif: compressing…")
                // Everything heavy off the main thread: payload, deflate, the mirror's first frame, the
                // cover's animation.
                let made = await Task.detached(priority: .userInitiated, operation: { () -> PreparedAnimation? in
                    let raw = animation.rawPayload
                    if useDelta, let delta = animation.deltaPayload {
                        return PreparedAnimation(animation: animation, raw: raw, packed: delta, isJPEG: true,
                                                 isDelta: true, firstFrame: animation.firstFrame240,
                                                 preview: animation.previewImage())
                    }
                    if useJPEG, let jpegs = animation.jpegPayload {
                        return PreparedAnimation(animation: animation, raw: raw, packed: jpegs, isJPEG: true,
                                                 firstFrame: animation.firstFrame240, preview: animation.previewImage())
                    }
                    guard let packed = ImageProcessor.deflateRaw(raw, allowLarger: true) else { return nil }
                    return PreparedAnimation(animation: animation, raw: raw, packed: packed,
                                             firstFrame: animation.firstFrame240, preview: animation.previewImage())
                }).value
                guard let made else { throw SpotifyDisplayError.conversionFailed }
                prep = made
            }
            let packedLimit = animation.side == 240 ? KeychainAnimation.maxPackedBytes240 : KeychainAnimation.maxPackedBytes
            guard prep.packed.count <= packedLimit else {
                throw SpotifyDisplayError.bleTransferRejected("This GIF is too big for the keychain. Try a shorter clip.")
            }
            lastPreparedAnimation = prep
            lastGIFPoster = animation.posterJPEG
            lastPictureIsGIF = true
            let raw = prep.raw
            let packed = prep.packed
            let firstFrame = prep.firstFrame
            let preview = prep.preview
            let convertMs = ms(since: convertStart)
            try ensureTransferEpoch(epochAtStart)

            // 1.28: a GIF from the owner's video may be in the board's memory or on its SD card: show it from
            // there. On a miss the board saves the transfer that follows. GIPHY GIFs are never stored.
            let fromCard = boardSupportsAnimCache && animation.keepOnKeychain && prep.isJPEG
            // MD5 of the whole transfer: worked out once, for the query and for Saved on your box.
            let cardKey: Data? = fromCard ? prep.cacheKey : nil
            // 1.26: the board may still hold this GIF in memory: show it from there (about a second).
            if fromCard || (replay && boardSupportsAnimReplay) {
                setLivePhase(fromCard ? "gif: looking on the keychain…" : "gif: replay from the keychain's memory…")
                noteDrawRequest(.image(firstFrame))
                let replayDrawGen = drawRequestGen
                let checkStart = CFAbsoluteTimeGetCurrent()
                let shown = try await sendCacheQuery(magic: fromCard ? animCacheMagic : animReplayMagic,
                                                     cacheKey: cardKey ?? prep.replayKey)
                try ensureTransferEpoch(epochAtStart)
                if shown {
                    if drawRequestGen == replayDrawGen { boardFrame = firstFrame }
                    playingAnimation = photoHold ? preview : nil
                    let totalMs = ms(since: totalStart)
                    lastTransferResult = "GIF from the keychain  \(secondsLabel(fromMs: totalMs))"
                    boardAckStatus = fromCard ? "Board ACK: GIF from the keychain" : "Board ACK: GIF replayed"
                    appendLog(TransferLogEntry(
                        cacheHit: true, transitionName: lastTransitionName, cacheCheckMs: ms(since: checkStart),
                        downloadMs: nil, convertMs: nil, uploadMs: 0,
                        totalMs: totalMs, outcome: "gif", thumbJPEG: Self.logThumb(animation.posterJPEG)
                    ))
                    if let cardKey {
                        ShownCovers.shared.recordPicture(kind: .gif, cacheKey: cardKey,
                                                         thumbJPEG: animation.posterJPEG, log: transferLog.last)
                    }
                    setLivePhase("last: GIF from memory \(secondsLabel(fromMs: totalMs))")
                    return
                }
                setLivePhase(fromCard ? "gif: not on the keychain yet, sending…" : "gif: not on the keychain any more, sending…")
            }
            try ensureGattReady()
            guard let p = peripheral, let img = imageChar else { throw SpotifyDisplayError.notConnected }

            awaitingImageComplete = true
            defer { awaitingImageComplete = false }
            transferContinuation?.resume(throwing: CancellationError())
            transferContinuation = nil

            // The mirror plays the board's transition into the first frame, doubled like the board draws it.
            noteDrawRequest(.image(firstFrame))
            let myDrawGen = drawRequestGen
            sendChosenTransition()  // a photo <-> cover swap's one-shot flip applies to GIFs too

            var header = Data()
            withUnsafeBytes(of: animMagic.littleEndian) { header.append(contentsOf: $0) }
            header.append(prep.isDelta ? jpegDeltaFormat : (prep.isJPEG ? jpegFormat : deflateFormat))
            header.append(UInt8(animation.side))
            withUnsafeBytes(of: UInt16(animation.count).littleEndian) { header.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(raw.count).littleEndian) { header.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(packed.count).littleEndian) { header.append(contentsOf: $0) }
            log("tx      animation header, \(animation.count) frames, \(raw.count / 1024) KB -> \(packed.count / 1024) KB \(prep.isDelta ? "jpeg delta" : (prep.isJPEG ? "jpeg" : "deflated"))", kind: .tx)

            boardLight = .new  // the board shows its loading light while the GIF arrives
            loadingSince = Date()
            // The main screen says GIFs take longer, with a rough time: ~65 KB/s over the L2CAP channel
            // (1.30), ~40 KB/s over GATT, as measured for covers.
            let rate: Double = l2capLink.isOpen ? 65_000 : 40_000
            sendingAnimationSeconds = max(2, Int((Double(packed.count) / rate).rounded()))
            sendingAnimation = true
            defer { sendingAnimation = false }
            setLivePhase("gif: sending BLE…")
            let uploadStart = CFAbsoluteTimeGetCurrent()
            // The board inflates up to ~1.4 MB and draws the transition before it ACKs: allow 20 s.
            try await writeTransfer(header: header, payload: packed, peripheral: p, characteristic: img,
                                    epochAtStart: epochAtStart, showProgress: true,
                                    ackTimeoutNs: 20_000_000_000)
            try ensureTransferEpoch(epochAtStart)
            let uploadMs = ms(since: uploadStart)
            log("rx      animation ACK", kind: .rx)
            if drawRequestGen == myDrawGen { boardFrame = firstFrame }
            playingAnimation = photoHold ? preview : nil
            isTransferring = false
            transferProgress = 0
            statusMessage = "Sent to display"

            let totalMs = ms(since: totalStart)
            lastTransferResult = "GIF shown  \(secondsLabel(fromMs: totalMs))"
            boardAckStatus = "Board ACK: GIF playing (\(animation.count) frames)"
            appendLog(TransferLogEntry(
                cacheHit: false, transitionName: lastTransitionName, cacheCheckMs: 0,
                downloadMs: nil, convertMs: convertMs, uploadMs: uploadMs,
                totalMs: totalMs, outcome: "gif", thumbJPEG: Self.logThumb(animation.posterJPEG)
            ))
            // Only GIFs from the owner's videos are kept on the card (1.28); GIPHY ones never are.
            if let cardKey {
                ShownCovers.shared.recordPicture(kind: .gif, cacheKey: cardKey, thumbJPEG: animation.posterJPEG, log: transferLog.last)
            }
            setLivePhase("last: GIF \(secondsLabel(fromMs: totalMs))")
        } catch {
            if !hadHold {
                photoHold = false
                photoHoldIsStartup = false
            }
            throw error
        }
    }

    enum PrefetchOutcome { case alreadyCached, stored, noArt }

    /// Puts the cover of a song that is NOT playing yet on the board's SD card, so that when it starts
    /// its cache check is a hit (~1.5 s instead of ~4 s). Never draws, never touches the preview art
    /// or status UI. A real track change calls `cancelOngoingTransfer()`, which bumps the epoch and
    /// aborts this at its next check; the board drops a partial frame on the next cache check.
    func prefetchTrack(imageURLs: [String], albumId: String?) async throws -> PrefetchOutcome {
        holdTransferBackgroundTime()
        defer { releaseTransferBackgroundTime() }
        let epochAtStart = transferEpoch
        guard let primaryURL = imageURLs.first else { return .noArt }

        if cacheReplyOwed || imageAckOwed { await waitForBoardIdle() }
        try ensureTransferEpoch(epochAtStart)
        // A photo upload cancels only the transfer on the link. A prefetch caught between covers would
        // otherwise start its probe mid-photo (the board drops a partial frame on any cache check).
        // CancellationError ends the whole prefetch loop in SpotifyManager.
        if photoHold { throw CancellationError() }

        let keySource = String.cacheKeySource(albumId: albumId, imageURL: primaryURL)
        let cacheKey = keySource.md5Digest
        if try await sendCacheQuery(magic: cacheProbeMagic, cacheKey: cacheKey) { return .alreadyCached }
        try ensureTransferEpoch(epochAtStart)

        let download = Task { try await self.fetchAlbumArtData(urlCandidates: imageURLs) }
        activeDownloadTask = download
        let data: Data
        do {
            data = try await download.value
        } catch {
            if activeDownloadTask == download { activeDownloadTask = nil }
            throw error
        }
        if activeDownloadTask == download { activeDownloadTask = nil }
        try ensureTransferEpoch(epochAtStart)

        let rgb565 = try await Task.detached(priority: .utility) {
            try ImageProcessor.convertToRGB565(imageData: data)
        }.value
        try ensureTransferEpoch(epochAtStart)
        if photoHold { throw CancellationError() }
        guard rgb565.count == imagePayloadBytes else { throw SpotifyDisplayError.conversionFailed }

        FrameCache.save(rgb565, for: keySource)  // the mirror has it when this song comes up
        _ = try await sendRGB565(rgb565, epochAtStart: epochAtStart, storeOnly: true)
        prefetchedKeySources.insert(keySource)
        return .stored
    }

    /// Ask ESP32 (firmware with stats magic) how many `.bin` files are in `/cache`.
    func refreshSDCacheCount() async throws {
        try ensureGattReady()
        guard let p = peripheral, let c = cacheChar else { throw SpotifyDisplayError.notConnected }

        statsContinuation?.resume(throwing: CancellationError())
        statsContinuation = nil

        var packet = Data()
        withUnsafeBytes(of: statsMagic.littleEndian) { packet.append(contentsOf: $0) }
        packet.append(Data(count: 16))

        statsCheckGen &+= 1
        let myGen = statsCheckGen
        let count = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int, Error>) in
            self.statsContinuation = cont
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard self.statsCheckGen == myGen, let c = self.statsContinuation else { return }
                self.statsContinuation = nil
                c.resume(throwing: SpotifyDisplayError.bleTimeout)
            }
            writeAcked(packet, for: c, on: p)
        }
        sdCacheEntryCount = count
    }

    private func ensureGattReady() throws {
        guard isConnected, statusChar != nil, cacheChar != nil, imageChar != nil, msgChar != nil, brightnessChar != nil else {
            throw SpotifyDisplayError.notConnected
        }
    }

    private func resetGattState() {
        statusChar = nil
        cacheChar = nil
        imageChar = nil
        msgChar = nil
        brightnessChar = nil
        statusLedChar = nil
        boxChar = nil
        boardFirmwareBuild = nil
        boardSupportsFastFirmware = false
        boardSupportsFirmwareL2CAP = false
        boardRequiresSignedFirmware = false
        finishBoxWrite(false)
        boardSupportsStatusLed = false
        boardSupportsLights = false
        connectedAt = nil
        sawReady = false
        boardSupportsDeflate = false
        boardSupportsJPEG = false
        boardSupportsTransitionMask = false
        sentTransitionMask = nil
        boardSupportsSpeeds = false
        boardSupportsDayNight = false
        boardSupportsSongText = false
        boardSupportsSongText2 = false
        lastSongTextKey = nil
        lastSongTextSig = nil
        // The box starts again on its waiting screen: the first cover confirmed after reconnecting sends the
        // words again (owner, 2026-12-06: they did not come back).
        songTextResendOnConfirm = true
        boardSupportsSongText3 = false
        boardSaysWords = false
        boxSaidWords()  // frees anyone still waiting
        lastWordsAt = .distantPast
        stopSongTextMirror()
        skipTimedFor = nil; coverShown = nil; songTextAheadUntil = .distantPast
        boardSupports128 = false
        boardSupportsNextTransition = false
        boardSupportsNewSong = false
        boardSupportsAnimation = false
        boardSupportsAnimReplay = false
        boardSupportsAnimJPEG = false
        boardSupportsAnimDelta = false
        boardSupportsAnimCache = false
        boardSupportsAnim240 = false
        boardSupportsRxCredit = false
        l2capLink.close()
        l2capOpening = false
        l2capUnusable = false
        linkSummary = nil
        lastWriteSize = 0
        boardLight = .off  // the board turns its LED off on disconnect
        flipNextDraw = false
        photoHold = false  // the board resets to its waiting screen on disconnect; the photo is gone
        photoHoldIsStartup = false
        // Waiting screen: nothing of ours is on the panel any more.
        boardFrame = nil
        boardFrameTask = nil
        transitionStartGen &+= 1
        lastDrawRequest = nil
        drawRequestGen &+= 1
        transitionStart = nil
        mirror.reset()
        failPending(error: SpotifyDisplayError.notConnected)
    }

    private func failPending(error: Error) {
        transferEpoch += 1
        cancelImageSuccessTimeoutTask()
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        readyContinuation?.resume(throwing: error)
        readyContinuation = nil
        cacheContinuation?.resume(throwing: error)
        cacheContinuation = nil
        transferContinuation?.resume(throwing: error)
        transferContinuation = nil
        cacheRenderContinuation?.resume(throwing: error)
        cacheRenderContinuation = nil
        awaitingCacheRenderConfirm = false
        cacheRenderConfirmed = false
        statsContinuation?.resume(throwing: error)
        statsContinuation = nil
        clearContinuation?.resume(throwing: error)
        clearContinuation = nil
        writeDrainContinuation?.resume()
        writeDrainContinuation = nil
        // Disconnected: the board's pending replies will never arrive.
        cacheReplyOwed = false
        imageAckOwed = false
        resumeBoardIdleWaitersIfIdle()
        if isTransferring {
            isTransferring = false
            transferProgress = 0
        }
    }

    /// Parks the chunk loop until CoreBluetooth can take another write-without-response.
    /// `peripheralIsReady` is not reliably delivered, above all with the app in the background: with a
    /// 100 ms re-check, background sends ran at ~3 KB/s, one ~244 B write per 100 ms (owner's test,
    /// 2026-12-04). Re-check every 5 ms instead; `drainFallbacks` counts how often the callback was missed.
    /// Exits when the epoch changes.
    private func awaitWriteWindow(peripheral: CBPeripheral, epochAtStart: UInt64) async {
        while !peripheral.canSendWriteWithoutResponse, epochAtStart == transferEpoch {
            drainWaits += 1
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                // Never overwrite a parked waiter (that leaks it and hangs its task forever).
                self.writeDrainContinuation?.resume()
                self.writeDrainContinuation = c
                self.writeDrainGen &+= 1
                let myGen = self.writeDrainGen
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    guard self.writeDrainGen == myGen, let pending = self.writeDrainContinuation else { return }
                    self.drainFallbacks += 1
                    self.writeDrainContinuation = nil
                    pending.resume()
                }
            }
        }
    }

    private enum L2CAPSendError: Error { case channelLost }

    /// BLE_PROTOCOL 1.30: opens the image channel once per connection (the board repeats its CAPS on every
    /// stats reply). iOS does not restore channels, so a reconnect or state restoration opens it again here.
    private func openL2CAPIfNeeded(psm: UInt16) {
        guard !l2capUnusable, !l2capOpening, !l2capLink.isOpen, isConnected, let p = peripheral else { return }
        l2capOpening = true
        log("tx      open L2CAP channel (PSM 0x\(String(psm, radix: 16)))", kind: .tx)
        p.openL2CAPChannel(CBL2CAPPSM(psm))
    }

    private func l2capFailed(_ reason: String) {
        guard !l2capUnusable else { return }
        l2capUnusable = true
        log("info    L2CAP: \(reason); images go over GATT for this connection", kind: .error)
        wakeTransferLoop()
    }

    private func wakeTransferLoop() {
        writeDrainContinuation?.resume()
        writeDrainContinuation = nil
    }

    /// Sends one transfer over the channel as records `[kind u8][len u16 LE][bytes]` (0x01 = the ffe3 header,
    /// 0x02 = payload). Whole records only: on a skip the record on its way is finished, then this stops, so
    /// the board's parser never loses its place. Backgrounded, iOS sends what it was handed on its own; the
    /// app is woken to hand it more by the board's `RX:` and heartbeat notifies (channel data wakes nothing).
    private func sendOverL2CAP(header: Data, payload: Data, epochAtStart: UInt64, storeOnly: Bool,
                               airStart: CFAbsoluteTime) async throws {
        var stream = Data(capacity: header.count + payload.count + 3 * (payload.count / Self.l2capRecordMax + 2))
        var recordEnds = [Int]()
        func record(_ kind: UInt8, _ body: Data) {
            stream.append(kind)
            stream.append(UInt8(body.count & 0xFF))
            stream.append(UInt8(body.count >> 8))
            stream.append(body)
            recordEnds.append(stream.count)
        }
        record(0x01, header)
        var o = 0
        while o < payload.count {
            let end = min(o + Self.l2capRecordMax, payload.count)
            record(0x02, payload.subdata(in: o..<end))
            o = end
        }
        if !storeOnly {
            isTransferring = true
            transferProgress = 0
        }
        lastTransferBytes = header.count + payload.count
        if !storeOnly { transferTotalBytes = header.count + payload.count }
        l2capSending = true
        defer { l2capSending = false }
        var sent = 0
        var waits = 0
        while sent < stream.count {
            var limit = stream.count
            if epochAtStart != transferEpoch {
                // Skipped or disconnected: finish the record on its way, then stop.
                guard l2capLink.isOpen, let b = recordEnds.first(where: { $0 >= sent }), b > sent else {
                    throw CancellationError()
                }
                limit = b
            }
            let n = l2capLink.write(stream, from: sent, upTo: limit)
            guard n >= 0 else { throw L2CAPSendError.channelLost }
            sent += n
            if !storeOnly, epochAtStart == transferEpoch { transferProgress = Double(sent) / Double(stream.count) }
            if sent < limit {
                waits += 1
                await awaitL2CAPRoom()
            }
        }
        // Every byte is in the channel (even if a skip came during the last record): the board will draw,
        // save and ACK this frame, so no cache check may go out before that ACK.
        if sent == stream.count { imageAckOwed = true }
        try ensureTransferEpoch(epochAtStart)
        lastTransferAirMs = ms(since: airStart)
        log("info    \(header.count + payload.count) B on air in \(lastTransferAirMs ?? 0) ms over L2CAP, \(recordEnds.count) records, waited \(waits)x\(UIApplication.shared.applicationState == .active ? "" : ", bg")", kind: .info)
    }

    /// Parks an L2CAP transfer until the stream has room, the board notifies (`RX:`, heartbeat), or 2 s pass.
    /// Unlike `awaitBoardProgress` it also waits after a skip, while the last record goes out.
    private func awaitL2CAPRoom() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            self.writeDrainContinuation?.resume()
            self.writeDrainContinuation = c
            self.writeDrainGen &+= 1
            let myGen = self.writeDrainGen
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard self.writeDrainGen == myGen, let pending = self.writeDrainContinuation else { return }
                self.drainFallbacks += 1
                self.writeDrainContinuation = nil
                pending.resume()
            }
        }
    }

    /// Parks the chunk loop until every image write with response has been answered (see the background
    /// branch in `writeTransfer`). A reply (or the board's heartbeat) wakes a backgrounded app; a 2 s
    /// re-check covers lost replies while the app is awake. Exits when the epoch changes.
    private func awaitImageWriteAcks(epochAtStart: UInt64) async {
        while imageWriteAcksPending > 0, epochAtStart == transferEpoch {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                self.writeDrainContinuation?.resume()
                self.writeDrainContinuation = c
                self.writeDrainGen &+= 1
                let myGen = self.writeDrainGen
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard self.writeDrainGen == myGen, let pending = self.writeDrainContinuation else { return }
                    self.drainFallbacks += 1
                    self.imageWriteAcksPending = 0  // a reply went missing: carry on
                    self.writeDrainContinuation = nil
                    pending.resume()
                }
            }
        }
    }

    /// Parks a background round until the board reports progress (`RX:`, BLE_PROTOCOL 1.29), a write reply
    /// or `peripheralIsReady` arrives. Any of these wakes a frozen app; the 2 s re-check only runs while it is
    /// awake. Exits when the epoch changes.
    private func awaitBoardProgress(epochAtStart: UInt64) async {
        guard epochAtStart == transferEpoch else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            self.writeDrainContinuation?.resume()
            self.writeDrainContinuation = c
            self.writeDrainGen &+= 1
            let myGen = self.writeDrainGen
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard self.writeDrainGen == myGen, let pending = self.writeDrainContinuation else { return }
                self.drainFallbacks += 1
                self.writeDrainContinuation = nil
                pending.resume()
            }
        }
    }

    private func signalReady() {
        sawReady = true
        pairingProblem = nil
        if let c = readyContinuation {
            readyContinuation = nil
            c.resume()
        }
    }

    private func waitForReady(seconds: Double = 6) async throws {
        if sawReady { return }
        readyCheckGen &+= 1
        let myGen = readyCheckGen
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.readyContinuation = cont
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard self.readyCheckGen == myGen, let c = self.readyContinuation else { return }
                self.readyContinuation = nil
                c.resume(throwing: SpotifyDisplayError.bleTimeout)
            }
        }
    }

    /// The latest `TIMES:` (BLE_PROTOCOL 1.42), until the next log entry takes it.
    private var lastBoardTimes: (hit: Bool, values: [String: Int])?

    /// "TIMES:new air=412,wait=3,…" / "TIMES:hit look=0,load=96,draw=610" → kind + values.
    nonisolated static func parseBoardTimes(_ text: String) -> (hit: Bool, values: [String: Int])? {
        guard text.hasPrefix("TIMES:") else { return nil }
        let rest = text.dropFirst("TIMES:".count)
        let parts = rest.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0] == "new" || parts[0] == "hit" else { return nil }
        var values: [String: Int] = [:]
        for pair in parts[1].split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, let v = Int(kv[1]) { values[String(kv[0])] = v }
        }
        return values.isEmpty ? nil : (parts[0] == "hit", values)
    }

    private func handleMessage(_ text: String) {
        if let times = Self.parseBoardTimes(text) {
            lastBoardTimes = times
            log("rx      \(text)", kind: .rx)
            return
        }
        if text == "HB" {
            onHeartbeat?()
            if l2capSending { wakeTransferLoop() }
            return
        }
        if text.hasPrefix("RX:") {
            // Transfer progress (1.29): not logged (one every 2 KB); wakes a parked background round.
            if let n = Int(text.dropFirst(3)) { boardRxBytes = n }
            writeDrainContinuation?.resume()
            writeDrainContinuation = nil
            return
        }
        if text.hasPrefix("ANIM_LOOP:") {
            // 1.35: one per GIF loop; not logged. 0 = a GIF just started (its real loop length comes next time).
            let ms = Int(text.dropFirst("ANIM_LOOP:".count)) ?? 0
            if ms == 0 { animLoopSeconds = nil } else if ms >= 100 { animLoopSeconds = Double(ms) / 1000 }
            animLoopCount &+= 1
            return
        }
        if text.hasPrefix("ERROR") {
            log("rx      \(text)", kind: .error)
        } else if text.hasPrefix("TRANSITION:") || text.hasPrefix(TransitionStartEvent.prefix) {
            log("rx      \(text)", kind: .transition)
        } else {
            log("rx      \(text)", kind: .rx)
        }
        if text == "READY" { signalReady() }
        if text == "CAPS:deflate" { boardSupportsDeflate = true }
        if text == "CAPS:jpeg" { boardSupportsJPEG = true }
        if text == "CAPS:transitions" {
            // The board repeats this on every stats reply (the app asks after each send): act on the first.
            let firstTime = !boardSupportsTransitionMask
            boardSupportsTransitionMask = true
            if firstTime { applyTransitionPrefs() }
        }
        if text.hasPrefix("CAPS:fw:") { boardFirmwareBuild = Int(text.dropFirst("CAPS:fw:".count)) }
        if text == "CAPS:fwfast" { boardSupportsFastFirmware = true }
        if text == "CAPS:fwl2cap" { boardSupportsFirmwareL2CAP = true }
        if text == "CAPS:fwsig" { boardRequiresSignedFirmware = true }
        if text.hasPrefix("FW:") { firmwareReply = text }
        if text == "CAPS:speeds" {
            let firstTime = !boardSupportsSpeeds
            boardSupportsSpeeds = true
            if firstTime { applyTransitionSpeeds() }
        }
        if text == "CAPS:next" { boardSupportsNextTransition = true }
        if text == "CAPS:songtext" {
            let firstTime = !boardSupportsSongText
            boardSupportsSongText = true
            if firstTime { refreshSongText() }
        }
        if text == "CAPS:songtext2" {
            let firstTime = !boardSupportsSongText2
            boardSupportsSongText2 = true
            // Once the box's abilities are known the words go (again) for the cover it shows (a flash counts too).
            if firstTime { refreshSongText() }
        }
        if text == "CAPS:words" { boardSaysWords = true }
        if text == "WORDS" { boxSaidWords() }
        if text == "CAPS:songtext3" {
            let firstTime = !boardSupportsSongText3
            boardSupportsSongText3 = true
            if firstTime { refreshSongText() }
        }
        if text == "CAPS:newsong" { boardSupportsNewSong = true }
        if text == "CAPS:anim" { boardSupportsAnimation = true }
        if text == "CAPS:replay" { boardSupportsAnimReplay = true }
        if text == "CAPS:animjpeg" { boardSupportsAnimJPEG = true }
        if text == "CAPS:animdelta" { boardSupportsAnimDelta = true }
        if text == "CAPS:daynight" {
            boardSupportsDayNight = true
            applyBoardTheme()
        }
        if text == "CAPS:animcache" { boardSupportsAnimCache = true }
        if text == "CAPS:anim240" { boardSupportsAnim240 = true }
        if text == "CAPS:rxcredit" { boardSupportsRxCredit = true }
        if text.hasPrefix("CAPS:l2cap:"), let psm = UInt16(text.dropFirst("CAPS:l2cap:".count)) { openL2CAPIfNeeded(psm: psm) }
        if text == "L2CAP:error" {
            // The board lost the record framing (1.30): it ignores the channel until it reopens.
            l2capFailed("board lost the record framing")
            l2capLink.close()
        }
        if text.hasPrefix("LINK:") { linkSummary = Self.linkSummary(text, writeSize: lastWriteSize) }
        if text.hasPrefix("ERROR: Animation JPEG") {
            // The next GIF this connection goes deflated (1.25).
            boardSupportsAnimJPEG = false
            boardSupportsAnimDelta = false
        }
        if text == "CAPS:lights" {
            // Repeated on every stats reply: send the style + colour once per connection.
            let firstTime = !boardSupportsLights
            boardSupportsLights = true
            if firstTime { writeStatusLight() }
        }
        if text == "DRAWN" {
            // The board's LED turned green as it sent this: the line does the same now.
            drawnAt = Date()
            boardShowsPicture = true
            boardLight = .off
            // Song covers only: photos and anything not started by processTrack pop nothing.
            if let kind = popupForNextDraw, !photoHold {
                drawnPopup = DrawnPopup(kind: kind)
            }
            popupForNextDraw = nil
            // On screen now: this song has been shown, whatever happens to the send on the phone.
            if let track = trackForNextDraw, !photoHold { markTrackPlayed(track) }
            trackForNextDraw = nil
        }
        if text == "CAPS:t128" {
            // Arrives after CAPS:speeds: send the speeds again, now for every index.
            let firstTime = !boardSupports128
            boardSupports128 = true
            if firstTime { applyTransitionSpeeds() }
        }
        if text.hasPrefix("ERROR: JPEG") {
            // The retry (and every later frame this connection) goes deflated, as before 1.27.
            boardSupportsJPEG = false
        }
        if text.hasPrefix("ERROR: Decompress") {
            // The retry (and every later frame this connection) goes raw.
            boardSupportsDeflate = false
        }

        // Firmware ERROR: replies reject the frame and reset its receive state; no ACK will follow.
        if text.hasPrefix("ERROR:") {
            imageAckOwed = false
            resumeBoardIdleWaitersIfIdle()
        }

        if text == "SUCCESS", awaitingImageComplete {
            if let c = transferContinuation {
                transferContinuation = nil
                cancelImageSuccessTimeoutTask()
                c.resume()
            }
        }

        if (text == "DRAWN" || text == "CACHE_RENDERED" || text == "SUCCESS"), !boardShowsPicture {
            boardShowsPicture = true
        }

        if (text == "CACHE_RENDERED" || text == "SUCCESS"), awaitingCacheRenderConfirm {
            cacheRenderConfirmed = true
            if let c = cacheRenderContinuation {
                cacheRenderContinuation = nil
                c.resume()
            }
        }

        if text.hasPrefix("ERROR:"), awaitingImageComplete, let c = transferContinuation {
            transferContinuation = nil
            cancelImageSuccessTimeoutTask()
            c.resume(throwing: SpotifyDisplayError.bleTransferRejected(String(text)))
            return
        }

        if text.hasPrefix("CACHE_COUNT:") {
            let rest = text.dropFirst("CACHE_COUNT:".count)
            let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if let n = Int(trimmed) {
                sdCacheEntryCount = n
                if let c = statsContinuation {
                    statsContinuation = nil
                    c.resume(returning: n)
                }
            } else if let c = statsContinuation {
                statsContinuation = nil
                c.resume(throwing: SpotifyDisplayError.conversionFailed)
            }
        }

        if text == "CACHE_CLEARED", let c = clearContinuation {
            clearContinuation = nil
            c.resume()
        }

        if text.hasPrefix("TRANSITION:") {
            let t = text.dropFirst("TRANSITION:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                lastTransitionName = t
                transitionEvent = TransitionEvent(name: t)
            }
        }

        if text.hasPrefix(TransitionStartEvent.prefix) {
            // A never-played song's cache check got a draw: it was on the card (saved ahead). The board's
            // light flashes blue right now; so does the line.
            // A cache check got a draw: the board lit blue (or the saved-ahead flashes) right as it sent this.
            if awaitingCacheRenderConfirm {
                boardLight = checkIsSavedAhead && !photoHold ? .ahead(since: Date()) : .cache
            }
            if loadingSince == nil { loadingSince = Date() }
            handleTransitionStart(text)
        }
    }

    /// Remembers what the board was just asked to draw (see `DrawRequest`).
    private func noteDrawRequest(_ request: DrawRequest) {
        lastDrawRequest = request
        drawRequestGen &+= 1
    }

    /// `TRANSITION_START:<index>:<seed>:<expectedMs>:<oldBlack>`: the board starts drawing now.
    /// Publishes the event and starts the cover mirror from the board's current frame.
    private func handleTransitionStart(_ text: String) {
        guard var event = TransitionStartEvent.parse(text) else {
            log("rx      unreadable \(text)", kind: .error)
            return
        }
        // The board's own screen (logo or "play something") is up, not a picture: this transition goes from
        // that screen into the cover, on the board and here (owner, 2026-12-06: "the board does a transition but
        // the app doesn't"). The cover spot stops showing the screen now, and the mirror starts from it.
        let screenUp = !boardShowsPicture
        boardShowsPicture = true
        var old: Data? = event.oldBlack ? nil : boardFrame
        if !event.oldBlack, screenUp, boardFrame == nil {
            let sinceConnect = connectedAt.map { Date().timeIntervalSince($0) } ?? 0
            let night = UserDefaults.standard.object(forKey: ThemeID.darkStorageKey) as? Bool ?? true
            old = BoxScreenMirror.frame565(kind: sinceConnect > Self.readyScreenAfter ? .ready : .boot, night: night)
        }
        // The board's current picture is a cache hit's that is still converting: wait for it below.
        let oldTask: Task<Data?, Never>? = event.oldBlack ? nil : boardFrameTask
        let request = lastDrawRequest
        lastDrawRequest = nil  // one request, one draw
        transitionStartGen &+= 1
        let tGen = transitionStartGen
        switch request {
        case .image(let frame)?:
            event.newFrame = frame
            boardFrame = frame
            boardFrameTask = nil
        case .cacheCheck(let frameTask)?:
            // Hit: the cover is still downloading / converting; hand it over when ready.
            boardFrameTask = frameTask
            let id = event.id
            let received = event.received
            Task { @MainActor in
                let frame = await frameTask.value
                // This transition is still the board's newest: its picture is what the board shows,
                // even if the app has since asked for another song (that one hasn't started drawing).
                if self.transitionStartGen == tGen {
                    if let frame { self.boardFrame = frame }
                    self.boardFrameTask = nil
                }
                guard let frame else { return }
                // Usually 0 now (FrameCache); anything larger is how late the mirror starts.
                let lateMs = Int(Date().timeIntervalSince(received) * 1000)
                if lateMs > 30 { self.log("mirror  cover frame ready \(lateMs) ms after the board started", kind: .info) }
                if self.transitionStart?.id == id {
                    self.transitionStart?.newFrame = frame
                    self.mirror.provideFrame(frame, for: id)
                }
            }
        case nil:
            // Not something this app asked for: nothing to mirror. Logged so a missing mirror (the app's
            // cover not playing the board's transition) shows up in the Live log.
            log("mirror  no draw request for this transition: the app's cover won't play it", kind: .info)
        }
        // Self-check: the board just started a transition the person switched off, so its mask is not
        // ours (a lost write, or a board that reset). Say so in the log and send it again now, so the
        // next cover is right. Index 255 = "none" (everything off), never a mismatch.
        if event.index != 255, TransitionCatalog.info(id: event.index) != nil,
           !TransitionPrefs.currentMask.contains(event.index) {
            let name = TransitionCatalog.info(id: event.index)?.name ?? "#\(event.index)"
            log("board played \(name), which is switched off: re-sending the transition list", kind: .error)
            sentTransitionMask = nil
            applyTransitionPrefs(beforeCaps: true)
        }
        transitionStart = event
        if let oldTask {
            mirror.begin(event, old: nil, oldLater: true)
            let id = event.id
            let fallback = old
            Task { @MainActor in
                let previous = await oldTask.value
                self.mirror.provideOld(previous ?? fallback, for: id)
            }
        } else {
            mirror.begin(event, old: old)
        }
    }

    private func onCharacteristicsReady() async {
        guard let p = peripheral else { return }
        for ch in [statusChar, cacheChar, imageChar, msgChar].compactMap({ $0 }) {
            p.setNotifyValue(true, for: ch)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        // Firmware notifies READY in onConnect, before we have subscribed, so that notify is lost.
        // The status characteristic is readable and holds 0x01 while connected; read it instead.
        if let status = statusChar {
            p.readValue(for: status)
        }
        // Reading it needs a paired link (1.39): on a new phone iOS asks for the code first.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self.isConnected, !self.sawReady { self.statusMessage = "Type the code shown on your box" }
        }
        do {
            try await waitForReady(seconds: 65)
            if !readyEpochCommittedForConnection {
                readyEpoch &+= 1
                readyEpochCommittedForConnection = true
            }
            statusMessage = "Ready"
            // Re-apply persisted brightness value on every reconnect.
            setBrightness(brightness)
            setStatusLedLevel(statusLedLevel)
            // The board's mask resets to all-on at boot. Send ours before the resync below draws the
            // first cover (writes on one characteristic are handled in order, so the board has the
            // mask before that cache check). The CAPS:transitions handler sends it again later.
            applyTransitionPrefs(beforeCaps: true)
            // 1.32: the board has no clock; give it ours before the first cover is saved (SD file dates).
            sendClock()
            // Trigger immediate SpotifyManager resync — works even if app is in background.
            onReadyCallback?()
            defer { sdCacheCountLoading = false }
            try await refreshSDCacheCount()
        } catch {
            statusMessage = "Connected (READY timed out — check ESP32)"
            sdCacheCountLoading = false
        }
    }
}

extension BLEManager: CBCentralManagerDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        Task { @MainActor in
            guard let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral], !peripherals.isEmpty else {
                return
            }
            let named = peripherals.first { $0.name == "Spotify Display" }
            self.pendingRestoredPeripheral = named ?? peripherals.first
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn {
                if let p = self.pendingRestoredPeripheral {
                    self.pendingRestoredPeripheral = nil
                    self.applyRestoredPeripheral(p, central: central)
                    return
                }
                let connecting = self.peripheral?.state == .connecting
                if !self.isConnected, !connecting {
                    self.startScanning()
                }
            } else {
                self.statusMessage = "Bluetooth unavailable"
            }
        }
    }

    /// After state restoration: reconnect if needed, or rediscover services if already connected.
    private func applyRestoredPeripheral(_ p: CBPeripheral, central: CBCentralManager) {
        switch p.state {
        case .connected:
            statusMessage = "Restoring connection…"
            enterConnectedStateAndDiscover(p)
        case .disconnected:
            peripheral = p
            p.delegate = self
            isConnected = false
            statusMessage = "Reconnecting…"
            central.connect(p, options: nil)
        case .connecting:
            peripheral = p
            p.delegate = self
            statusMessage = "Connecting…"
        case .disconnecting:
            peripheral = p
            p.delegate = self
            statusMessage = "Disconnecting…"
        @unknown default:
            peripheral = p
            p.delegate = self
            statusMessage = "Connecting…"
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        Task { @MainActor in
            // Name may arrive only in the scan response (firmware uses setScanResponse), so check both.
            guard peripheral.name == "Spotify Display" || advertisedName == "Spotify Display" else { return }
            self.statusMessage = "Connecting…"
            self.peripheral = peripheral
            central.stopScan()
            central.connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.enterConnectedStateAndDiscover(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.statusMessage = "Connect failed"
            self.notePairingError(error)
            self.startScanning()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.isConnected = false
            self.boardScreenGen &+= 1
            self.boardShowsPicture = false
            self.readyEpochCommittedForConnection = false
            self.sdCacheEntryCount = nil
            self.sdCacheCountLoading = false
            self.ackedWritesDone = self.ackedWritesIssued
            self.flushSongTextMirror()
            self.resetGattState()
            self.notePairingError(error)
            self.statusMessage = "Disconnected — retrying…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.startScanning()
            }
        }
    }
}

extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let services = peripheral.services else { return }
            for s in services where s.uuid == self.serviceUUID {
                peripheral.discoverCharacteristics(
                    [self.statusUUID, self.cacheUUID, self.imageUUID, self.messageUUID, self.brightnessUUID,
                     self.statusLedUUID, self.boxUUID],
                    for: s
                )
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            guard let chars = service.characteristics else { return }
            for ch in chars {
                switch ch.uuid {
                case self.statusUUID: self.statusChar = ch
                case self.cacheUUID: self.cacheChar = ch
                case self.imageUUID: self.imageChar = ch
                case self.messageUUID: self.msgChar = ch
                case self.brightnessUUID: self.brightnessChar = ch
                case self.boxUUID: self.boxChar = ch
                case self.statusLedUUID:
                    self.statusLedChar = ch
                    self.boardSupportsStatusLed = true
                default: break
                }
            }
            if self.statusChar != nil, self.cacheChar != nil, self.imageChar != nil, self.msgChar != nil, self.brightnessChar != nil {
                Task { await self.onCharacteristicsReady() }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // Copy the value NOW. `characteristic.value` is the characteristic's *latest* value: the
        // board sends several Message notifies back-to-back (CACHE_HIT_MS, TRANSITION, CACHE_RENDERED,
        // SUCCESS, plus HB every second), and reading it inside the Task below returned whichever
        // arrived last. CACHE_RENDERED and SUCCESS were lost that way, causing bogus "render
        // confirmation missing" re-sends and 8 s SUCCESS timeouts. Callbacks arrive in order on the
        // main queue, so per-callback copies keep every message.
        guard error == nil, let data = characteristic.value else {
            Task { @MainActor in self.notePairingError(error) }
            return
        }
        let uuid = characteristic.uuid
        Task { @MainActor in
            self.ackedWriteFinished()
            switch uuid {
            case self.statusUUID:
                if data.count == 1, data[0] == 0x01 { self.signalReady() }

            case self.cacheUUID:
                guard data.count == 1 else { break }
                // Only one check is ever owed (processTrack waits before asking again), so this reply
                // belongs to the pending continuation, or to a check the app already gave up on.
                self.cacheReplyOwed = false
                if let c = self.cacheContinuation {
                    self.cacheContinuation = nil
                    c.resume(returning: data[0] == 0x01)
                }
                self.resumeBoardIdleWaitersIfIdle()

            case self.imageUUID:
                if data.count == 1, data[0] == 0x01 || data[0] == 0x02 {
                    self.imageAckOwed = false
                    self.resumeBoardIdleWaitersIfIdle()
                }
                if data.count == 1, self.awaitingImageComplete, let c = self.transferContinuation {
                    switch data[0] {
                    case 0x01:
                        self.transferContinuation = nil
                        self.cancelImageSuccessTimeoutTask()
                        c.resume()
                    case 0x02:
                        self.transferContinuation = nil
                        self.cancelImageSuccessTimeoutTask()
                        c.resume(throwing: SpotifyDisplayError.bleTransferRejected("Display reported transfer error (0x02)"))
                    default:
                        break
                    }
                }

            case self.messageUUID:
                if let text = String(data: data, encoding: .utf8) {
                    self.handleMessage(text)
                }

            default:
                break
            }
        }
    }

    /// Replies to writes with response. Only the Image characteristic's matter: they let a backgrounded
    /// transfer go on (`awaitImageWriteAcks`).
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let uuid = characteristic.uuid
        Task { @MainActor in
            self.ackedWriteFinished()
            if uuid == self.boxUUID { self.finishBoxWrite(error == nil) }
            self.notePairingError(error)
            guard let img = self.imageChar, img.uuid == uuid else { return }
            if self.imageWriteAcksPending > 0 { self.imageWriteAcksPending -= 1 }
            if self.imageWriteAcksPending == 0 {
                self.writeDrainContinuation?.resume()
                self.writeDrainContinuation = nil
            }
        }
    }

    /// BLE_PROTOCOL 1.30: the image channel opened (or did not).
    nonisolated func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        Task { @MainActor in
            self.l2capOpening = false
            guard self.isConnected, self.peripheral === peripheral else { return }
            guard let channel, error == nil else {
                self.l2capFailed("channel did not open (\(error?.localizedDescription ?? "?"))")
                return
            }
            self.l2capLink.attach(channel, onWake: { [weak self] in
                self?.wakeTransferLoop()
            }, onClosed: { [weak self] reason in
                self?.l2capFailed(reason)
            })
            self.log("rx      L2CAP channel open (PSM 0x\(String(channel.psm, radix: 16)))", kind: .rx)
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            self.writeDrainContinuation?.resume()
            self.writeDrainContinuation = nil
        }
    }
}

extension BLEManager {
    /// Sliders call the setters below on every step, and each BLE write waits for a response. While a
    /// slider moves, writes go out at most every 100 ms per setting; the latest value always goes last.
    private func throttledWrite(_ setting: ThrottledSetting, _ write: @escaping () -> Void) {
        let wait = 0.1 - Date().timeIntervalSince(lastSettingWriteAt[setting] ?? .distantPast)
        guard wait > 0 else {
            lastSettingWriteAt[setting] = Date()
            write()
            return
        }
        guard settingWriteScheduled.insert(setting).inserted else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self else { return }
            self.settingWriteScheduled.remove(setting)
            self.lastSettingWriteAt[setting] = Date()
            write()
        }
    }

    /// Writes one byte to `characteristic` if the board has it.
    private func writeByte(_ value: UInt8, to characteristic: CBCharacteristic?) {
        guard let p = peripheral, let c = characteristic else { return }
        var b = value
        writeAcked(Data(bytes: &b, count: 1), for: c, on: p)
    }

    func setBrightness(_ value: UInt8) {
        brightness = value
        throttledWrite(.brightness) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Int(self.brightness), forKey: "ble_brightness")
            self.writeByte(self.brightness, to: self.brightnessChar)
        }
    }

    /// Status LED brightness, 0...255 of the board's safe cap (BLE_PROTOCOL 1.13). Saved, then sent
    /// if the board has the characteristic; otherwise it is sent on the next connect to newer firmware.
    func setStatusLedLevel(_ value: UInt8) {
        statusLedLevel = value
        throttledWrite(.statusLed) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Int(self.statusLedLevel), forKey: "ble_status_led")
            self.writeStatusLight()
        }
    }

    /// Consumer / developer lights (BLE_PROTOCOL 1.19). Saved, then sent with the level.
    func setLightStyle(_ style: LightStyle) {
        lightStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: LightStyle.storageKey)
        writeStatusLight()
        log("tx      status light: \(style.title)", kind: .tx)
    }

    /// The consumer loading pulse's colour (BLE_PROTOCOL 1.19).
    func setLoadingColour(_ colour: LoadingColour) {
        loadingColour = colour
        UserDefaults.standard.set(colour.rawValue, forKey: LoadingColour.storageKey)
        writeStatusLight()
    }

    /// Loading colour from the colour wheel (BLE 1.23): selects `.custom` too. Throttled, since the
    /// wheel reports every drag step.
    func setCustomLoadingColour(_ hex: UInt32) {
        customLoadingHex = hex & 0xFFFFFF
        loadingColour = .custom
        UserDefaults.standard.set(Int(customLoadingHex), forKey: LoadingColour.customStorageKey)
        UserDefaults.standard.set(LoadingColour.custom.rawValue, forKey: LoadingColour.storageKey)
        throttledWrite(.lightColour) { [weak self] in self?.writeStatusLight() }
    }

    /// The gradient loading colour's colours (BLE 1.24, 1-6 of them); selects `.gradient` too. Throttled
    /// like the wheel.
    func setGradient(_ hexes: [UInt32]) {
        let clean = Array(hexes.prefix(LoadingColour.gradientMax)).map { $0 & 0xFFFFFF }
        guard !clean.isEmpty else { return }
        gradientHexes = clean
        loadingColour = .gradient
        UserDefaults.standard.set(clean.map { Int($0) }, forKey: LoadingColour.gradientStorageKey)
        UserDefaults.standard.set(LoadingColour.gradient.rawValue, forKey: LoadingColour.storageKey)
        throttledWrite(.lightColour) { [weak self] in self?.writeStatusLight() }
    }

    /// The light while a song is on the board (BLE 1.23): off, rainbow, a static colour or the album's.
    func setSongLight(_ mode: SongLight) {
        songLight = mode
        UserDefaults.standard.set(mode.rawValue, forKey: SongLight.storageKey)
        if mode == .album, let frame = boardFrame { albumLightHex = AlbumLightColour.from(rgb565: frame) }
        writeStatusLight()
        log("tx      song light: \(mode.title)", kind: .tx)
    }

    /// The static song colour (a swatch or the colour wheel); selects `.colour` too.
    func setSongLightColour(_ hex: UInt32) {
        songLightHex = hex & 0xFFFFFF
        songLight = .colour
        UserDefaults.standard.set(Int(songLightHex), forKey: SongLight.staticStorageKey)
        UserDefaults.standard.set(SongLight.colour.rawValue, forKey: SongLight.storageKey)
        throttledWrite(.lightColour) { [weak self] in self?.writeStatusLight() }
    }

    /// Rainbow speeds (BLE 1.34). Setting one also selects that rainbow.
    func setLoadingRainbowSpeed(_ speed: RainbowSpeed) {
        loadingRainbowSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: RainbowSpeed.loadingKey)
        setLoadingColour(.rainbow)
    }

    func setSongRainbowSpeed(_ speed: RainbowSpeed) {
        songRainbowSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: RainbowSpeed.songKey)
        setSongLight(.rainbow)
    }

    /// The song fade's colours (BLE 1.34, 1-6 of them); selects `.fade` too. Throttled like the wheel.
    func setSongFade(_ hexes: [UInt32]) {
        let clean = Array(hexes.prefix(LoadingColour.gradientMax)).map { $0 & 0xFFFFFF }
        guard !clean.isEmpty else { return }
        songFadeHexes = clean
        songLight = .fade
        UserDefaults.standard.set(clean.map { Int($0) }, forKey: SongLight.fadeStorageKey)
        UserDefaults.standard.set(SongLight.fade.rawValue, forKey: SongLight.storageKey)
        throttledWrite(.lightColour) { [weak self] in self?.writeStatusLight() }
    }

    /// A new cover is on (or going onto) the board: in album mode, work out its colour and send it. The
    /// board keeps it dark through the loading pulse and green, then fades it in.
    private func updateAlbumLight() {
        guard songLight == .album, let frame = boardFrame else { return }
        let hex = AlbumLightColour.from(rgb565: frame)
        guard hex != albumLightHex else { return }
        albumLightHex = hex
        writeStatusLight()
    }

    /// Spotify has no song (BLE 1.22): the keychain loops a slow rainbow until one plays. Sent with
    /// every status-light write, so a reconnect picks it up too.
    func setNothingPlaying(_ on: Bool) {
        guard on != nothingPlaying else { return }
        nothingPlaying = on
        writeStatusLight()
        if isConnected { log("tx      status light: \(on ? "nothing playing, rainbow" : "song playing")", kind: .tx) }
    }

    /// Settings' colour picker appeared (true) or went away (false).
    func setLightPreview(_ on: Bool) {
        guard on != lightPreviewHold else { return }
        lightPreviewHold = on
        writeStatusLight()
    }

    /// ffe6: [level, style, colour, preview, nothing playing, song light, song R, G, B, custom R, G, B,
    /// gradient count, gradient RGB x count, song fade count, song fade RGB x count, loading rainbow turn
    /// (100 ms steps), song rainbow turn (1 s steps)] (up to 52 bytes)
    /// to boards that said `CAPS:lights` (1.19-1.22 boards read only what they know and ignore the rest;
    /// they show the custom loading colour 12 as blue); just [level] to older ones (they drop any other
    /// length, which would lose the level).
    private func writeStatusLight() {
        guard let p = peripheral, let c = statusLedChar else { return }
        // Wheel colours are gamma-decoded for the LED (`LightPalette.ledHex`); the album colour already is.
        let song = songLight == .album ? albumLightHex : LightPalette.ledHex(songLightHex)
        // 1.35 (a background relaunch by state restoration is never "on screen").
        let onScreen: UInt8 = appOnScreen && UIApplication.shared.applicationState != .background ? 1 : 0
        func rgb(_ hex: UInt32) -> [UInt8] { [UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF)] }
        // Built step by step: as one expression it was too much for the type checker (CI, 2026-12-06).
        var bytes: [UInt8] = [statusLedLevel]
        if boardSupportsLights {
            let hold: UInt8 = lightPreviewHold ? 1 : 0
            let idle: UInt8 = nothingPlaying ? 1 : 0
            bytes += [UInt8(lightStyle.rawValue), UInt8(loadingColour.rawValue), hold, idle, UInt8(songLight.rawValue)]
            bytes += rgb(song)
            bytes += rgb(LightPalette.ledHex(customLoadingHex))
            // 1.24: gradient colour count, then the colours
            bytes.append(UInt8(gradientHexes.count))
            for hex in gradientHexes { bytes += rgb(LightPalette.ledHex(hex)) }
            // 1.34: song fade colour count, then the colours (older boards ignore the extra bytes)
            bytes.append(UInt8(songFadeHexes.count))
            for hex in songFadeHexes { bytes += rgb(LightPalette.ledHex(hex)) }
            // 1.34: rainbow speeds
            bytes.append(UInt8(loadingRainbowSpeed.loadingSeconds * 10))
            bytes.append(UInt8(songRainbowSpeed.songSeconds))
            // 1.35: the app is on screen (the board sends ANIM_LOOP only then)
            bytes.append(onScreen)
        }
        writeAcked(Data(bytes), for: c, on: p)
    }

    func clearDisplayCache() async throws {
        try ensureGattReady()
        guard let p = peripheral, let c = cacheChar else { throw SpotifyDisplayError.notConnected }
        clearContinuation?.resume(throwing: CancellationError())
        clearContinuation = nil
        var packet = Data()
        withUnsafeBytes(of: UInt32(0xCAC4E1EA).littleEndian) { packet.append(contentsOf: $0) }
        packet.append(Data(count: 16))
        clearCheckGen &+= 1
        let myGen = clearCheckGen
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.clearContinuation = cont
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard self.clearCheckGen == myGen, let pending = self.clearContinuation else { return }
                self.clearContinuation = nil
                pending.resume(throwing: SpotifyDisplayError.bleTimeout)
            }
            writeAcked(packet, for: c, on: p)
        }
        try await refreshSDCacheCount()
    }

    /// "LINK:phy=2M,dle=251,int=15.00,mtu=247" -> "2M · 251 B packets · 15.00 ms · MTU 247 · writes 244 B".
    /// Unknown values (0) are left out.
    static func linkSummary(_ text: String, writeSize: Int) -> String {
        var v: [String: String] = [:]
        for pair in text.dropFirst(5).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { v[String(kv[0])] = String(kv[1]) }
        }
        var parts: [String] = []
        if let phy = v["phy"], phy != "0M" { parts.append(phy) }
        if let dle = v["dle"], dle != "0" { parts.append("\(dle) B packets") }
        if let int = v["int"], int != "0.00" { parts.append("\(int) ms") }
        if let mtu = v["mtu"], mtu != "0" { parts.append("MTU \(mtu)") }
        if writeSize > 0 { parts.append("writes \(writeSize) B") }
        return parts.isEmpty ? "link: not known yet" : parts.joined(separator: " · ")
    }

}

