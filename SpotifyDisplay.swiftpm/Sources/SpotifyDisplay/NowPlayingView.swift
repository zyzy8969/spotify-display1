import SwiftUI
import UIKit
import PhotosUI

// MARK: - Layout metrics

enum ArtMetrics {
    static let maxSide: CGFloat = 316

    /// Widest the app's column gets (iPad, Mac, a wide window): everything stays a phone-shaped column,
    /// centred, so nothing stretches across a big screen.
    static let maxColumn: CGFloat = 600
    /// Widest a page gets (Settings, Library, Stats on iPad / Mac): room for its sections in columns
    /// (`PageColumns`), so they fit without scrolling. Now, setup and sign-in keep `maxColumn`.
    static let maxPage: CGFloat = 1200

    /// The cover's cap for this width (owner, 2026-12-06: "optimize the all devices"): phones up to the
    /// 6.3" size keep 316, the tuned size; Plus / Pro Max phones go to 380; iPad and Mac columns to 460.
    /// The height share below still limits it, so short screens (SE) shrink it instead.
    static func cap(forWidth width: CGFloat) -> CGFloat {
        if width > 500 { return 460 }
        if width > 410 { return 380 }
        return maxSide
    }

    /// Square side for the big cover. Depends only on the safe-area size of the screen (and whether
    /// text is at an accessibility size), never on sibling views, so badges, progress and errors
    /// coming and going cannot resize the art.
    static func side(for size: CGSize, margin: CGFloat, accessibilityText: Bool = false) -> CGFloat {
        let byWidth = size.width - margin * 2
        // 0.42 (was 0.46): the Figma column also holds the status line, the song bar and the chips row.
        // 0.45 (owner, 2026-12-05: "a smudge bigger").
        let byHeight = size.height * (accessibilityText ? 0.34 : 0.45)
        return max(120, min(cap(forWidth: size.width), byWidth, byHeight)).rounded(.down)
    }

    /// Nerd mode: the small cover at the top left. 11% of the screen height, kept within 76...92 pt,
    /// so the live details sit high and the session log gets most of the height.
    static func nerdSide(for size: CGSize) -> CGFloat {
        min(92, max(76, (size.height * 0.11).rounded(.down)))
    }

    /// Nerd mode's progress line is thinner than the normal one.
    static let nerdStripThickness: CGFloat = 3

    /// Text size multiplier for the compact player and the log in nerd mode.
    static let compactTextScale: CGFloat = 0.75

    /// Smallest gap between the header and the big cover; the column is centred in what is left.
    static func topGap(for size: CGSize) -> CGFloat {
        min(28, max(8, size.height * 0.025))
    }

    /// Bottom breathing room: the home indicator already reserves space on Face ID phones;
    /// home-button phones (no bottom inset) need a little more.
    static func bottomPadding(safeAreaBottom: CGFloat) -> CGFloat {
        safeAreaBottom > 0 ? 4 : 14
    }

    /// The quiet stats line under the controls only shows when the screen has room for it.
    static func showsSummary(for size: CGSize, dynamicTypeSize: DynamicTypeSize) -> Bool {
        size.height >= 690 && dynamicTypeSize <= .xxLarge
    }
}

/// Timing for the nerd-mode switch. One spring moves the cover, the track info and the controls;
/// the area under them (log in nerd mode, footer + stats in normal mode) follows a beat later and
/// leaves first, quickly. Reduce Motion: a 0.2 s dip-and-return crossfade, nothing moves.
enum ModeMotion {
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.86)
    /// How long after the cover starts moving the lower area comes in.
    static let lowerDelay = 0.12
    /// The lower area slides up this far as it fades in.
    static let lowerRise: CGFloat = 14
    static let lowerExit = Animation.easeOut(duration: 0.12)
    /// The mode's own lower area fades in once the pieces have mostly moved.
    static let lowerEnter = Animation.easeOut(duration: 0.22).delay(0.14)
    /// Nerd -> normal: the log is gone after this long, then the cover grows back.
    static let exitLead = 0.09
    static let reducedHalf = 0.1
}

// MARK: - Nerd mode settings

/// Nerd mode is two switches: Settings turns the feature on (the terminal icon appears in the header),
/// and the icon flips the layout. `layoutKey` keeps its old name so the last layout is remembered.
enum NerdMode {
    static let enabledKey = "nerdModeEnabled"
    static let layoutKey = "showDebugInfo"

    /// Whether the nerd layout should show. Also migrates once: someone who had the layout on before
    /// the Settings switch existed gets the switch turned on, so their layout and icon stay.
    static var isOn: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: enabledKey) == nil, defaults.bool(forKey: layoutKey) {
            defaults.set(true, forKey: enabledKey)
        }
        return defaults.bool(forKey: enabledKey) && defaults.bool(forKey: layoutKey)
    }
}

// MARK: - Now playing

/// Main screen while signed in to Spotify. Covers the Crayon "playing" and "sending" artboards
/// (and their Quiet / Keyring counterparts) — sending is a state of this screen, not a new screen.
/// Each theme dresses it its own way: Crayon tilts the cover, Quiet lights the room with its glow
/// (`AmbientArt`), Keyring draws the keychain around it (`KeychainHousing`).
///
/// Normal mode: the big cover centred with the strip, track info, controls, footer and (on taller
/// screens) a quiet stats line under it. Nerd mode (`NerdMode`: on in Settings, then the header's
/// terminal icon): the cover goes small to the top left with the track info and
/// controls to its right, the strip across the width, and the live details + session log below.
///
/// Both modes are one view tree: the single `ArtStage` keeps its identity (so a mirrored transition
/// keeps playing) and only its size and place animate.
struct NowPlayingScreen: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager
    let onOpen: (Panel) -> Void
    /// The UI scale, for Now's own column cap (`ArtMetrics.maxColumn`).
    @Environment(\.uiScale) private var k

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Nerd layout as the person set it with the header's terminal icon (remembered across launches).
    @AppStorage(NerdMode.layoutKey) private var nerdMode = false
    /// Settings > Nerd mode: shows the terminal icon. Off = no icon and the normal layout.
    @AppStorage(NerdMode.enabledKey) private var nerdEnabled = false
    /// Nerd mode as laid out right now. Follows `nerdOn` through `applyMode`.
    @State private var layoutNerd = NerdMode.isOn
    /// Live's log and lists start building once the switch into Live has finished moving, not on its first frame
    /// (owner, 2026-12-06: going into Live, from Now or Settings, was choppy; coming out was smooth because
    /// nothing new is built then). Off at once when Live closes.
    @State private var liveReady = NerdMode.isOn
    /// The last Spotify / send problem, kept up at least 4 s so a retrying poll can't make it blink.
    @State private var heldNote: String?
    @State private var heldNoteSince = Date.distantPast
    /// Reduce Motion crossfade: the player dips to the background and comes back.
    @State private var playerOpacity: Double = 1
    @State private var modeGen = 0

    @State private var photoError: String?
    /// The alert is about a GIF (its title says so).
    @State private var photoErrorIsGIF = false
    /// The GIF being downloaded / sent; a newer tap cancels it.
    @State private var gifTask: Task<Void, Never>?
    /// The Photos page (header icon).
    @State private var showPhotos = false
    /// Which tab shows (Figma: Now / Library / Box).
    @State private var tab: AppTab = .now
    /// Settings is open under the header, in place of the player (owner, 2026-12-05: "the cover should go to
    /// where it says connected", not the Live layout).
    @State private var settingsOpen = false
    /// The cover's flight between the player and Settings' box card: `coverAtCard` picks which of the two
    /// places the flying copy follows (`matchedGeometryEffect`); `coverFlying` shows that copy (and hides
    /// the two real ones) only while it moves.
    @Namespace private var coverNS
    @State private var coverAtCard = false
    @State private var coverFlying = false
    /// Measured places of the player's box and the card's box (`coverFrameSource`).
    @State private var coverFrames = CoverFrames()
    /// When the running send started moving bytes, for the live KB/s on the status line.
    @State private var transferStartedAt: Date?
    /// What the keychain shows right now, decoded once per change instead of on every render.
    @State private var shownImage: UIImage?
    /// A fresh send's new cover, held back until the board confirms it. The firmware draws a new
    /// frame only when it is whole (with a transition, just before its ACK) and leaves the old
    /// picture up if the send fails, so the app does the same.
    @State private var pendingImage: UIImage?
    /// Newest transfer-log entry when the pending send began; a newer non-cache entry at the end
    /// of the send means it succeeded.
    @State private var pendingSinceLogID: UUID?

    // Photo / song card stack: the picture not on the display peeks out behind the cover.
    /// The front cover is the uploaded photo (set when the board confirms the photo).
    @State private var shownIsPhoto = false
    /// Latest song cover shown, kept while a photo covers it.
    @State private var songImage: UIImage?
    /// Last uploaded photo, decoded once.
    @State private var photoImage: UIImage?
    /// A tap swap in flight: the card behind takes the picture that was in front, and the glow behind
    /// the cover takes the one coming, right at the tap (owner, 2026-11-23: "should update quicker"),
    /// instead of when the keychain confirms. Cleared once the front changes, or the swap fails.
    @State private var swapBack: UIImage?
    @State private var swapFront: UIImage?
    /// Back from a photo to the song: its words stay hidden until the box puts them up again (its `WORDS`, sent as the
    /// green light turns to the song's colour; owner, 2026-12-10: "should fully popup once the color changes from
    /// green"), or 1.5 s past the green if the box never says. Before, they popped in while the cover was still
    /// changing ("glitchy because the details are trying to pop up while it's supposed to be changing").
    @State private var wordsHeldSince: Date?
    @State private var swapGen = 0
    /// Taps while a swap is still landing: odd = one more flip is owed once it lands (two cancel out).
    /// Sending each tap at once made the front and back show the same picture for a moment (owner, 2026-12-06).
    @State private var queuedFlips = 0
    /// The box spins once per swap, while the board's transition for it plays on its screen (owner, 2026-12-06:
    /// the Settings flip "everywhere the box appears").
    @State private var flipTurns: Double = 0

    // Progress line under the cover (see `LiveStrip`).
    @State private var stripRun: StripRun = .idle
    /// Newest transfer-log entry when the current send began; a newer entry at its end = success.
    @State private var stripSinceLogID: UUID?
    /// Highest fill the real BLE progress has reached in this send, so the line never moves back.
    @State private var stripBleFloor: Double = 0
    /// This run's line shows the real BLE percentage (a GIF), set when its send starts.
    @State private var stripExact = false
    @State private var stripToken = 0

    /// The GIF last sent from here, for its title under the cover (GIPHY's title; video GIFs have none).
    @State private var gifTitle: String?
    /// That GIF was made from the person's own video (not GIPHY).
    @State private var gifFromVideo = false
    /// The small brightness control (the "☼ 70%" chip).
    @State private var showBrightness = false
    /// The person's switched-off transitions, for the transition chip (same storage as the picker).
    @AppStorage(TransitionPrefs.storageKey) private var disabledTransitionsRaw = ""
    /// The launch intro is still up: the cover and the words wait out of place, then move in.
    @Environment(\.introHidesApp) private var introHidesApp
    /// Board day / night, for the song-name band (black band at night, white by day).
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true
    /// How far the Library / Settings has been swiped away from the left edge (0...1): Now shows through.
    @State private var libraryBack: CGFloat = 0
    @State private var settingsBack: CGFloat = 0
    @State private var settingsAtRoot = true
    /// Settings is built once (after launch) and kept, hidden, so opening it is only a fade and the cover's flight:
    /// building it at the start of the animation made the first frames stutter (owner, 2026-12-09).
    @State private var settingsMounted = false

    var body: some View {
        // No bottom bar (Figma, owner 2026-12-05): Library and Settings open from the header's squares
        // and slide in over Now; their "‹ Now" goes back.
        // The Library opens under the header like Settings, so the header (and its small controls) stays on top
        // (owner, 2026-12-09: "it should also appear on the top in library").
        nowPage
            .environment(\.tabPage, tab == .now ? nil : { go(.now) })
            .onChange(of: bleManager.isTransferring) { sending in
                transferStartedAt = sending ? Date() : nil
            }
    }

    private func go(_ page: AppTab) {
        if page != .now { libraryBack = 0 }
        if page == .library && settingsOpen {
            // Straight from Settings: no cover flight (the player stays hidden), Settings fades as the Library comes.
            coverFlying = false
            coverAtCard = false
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : FluidSpring.move) {
                settingsOpen = false
                tab = page
            }
            return
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : FluidSpring.move) {
            tab = page
        }
    }

    /// Settings or the Library covers the player: its words and controls go, the header's small ones come.
    private var overPlayer: Bool { settingsOpen || tab == .library }

    private var libraryPage: some View {
        PhotoLibraryView(
            onPicked: { item in go(.now); showPhoto(item) },
            onChoose: { jpeg in
                PhotoLibrary.shared.add(jpeg)
                go(.now)
                sendPhoto(jpeg)
            },
            onGIF: { choice in go(.now); sendGIF(choice) }
        )
    }

    private var nowPage: some View {
        GeometryReader { geo in
            let bottomPad = ArtMetrics.bottomPadding(safeAreaBottom: geo.safeAreaInsets.bottom)
            let scrolls = dynamicTypeSize.isAccessibilitySize
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, theme.margin)
                    .frame(maxWidth: ArtMetrics.maxColumn * k)
                    // The last-transition bubble hangs below the header, over the cover.
                    .zIndex(1)
                ZStack(alignment: .top) {
                    ScrollIf(enabled: scrolls) {
                        player(size: CGSize(width: min(geo.size.width, ArtMetrics.maxColumn * k),
                                            height: geo.size.height), scrolls: scrolls)
                    }
                    .frame(maxWidth: ArtMetrics.maxColumn * k)
                    .padding(.bottom, bottomPad)
                    // Only fades: a scale here moved the cover's landing spot while the copy flew to it, so the
                    // copy chased a moving target (owner, 2026-12-09: Settings to main "not smooth").
                    .opacity(settingsOpen ? settingsBack * playerOpacity
                             : (tab == .library ? libraryBack * playerOpacity : playerOpacity))
                    .allowsHitTesting(!overPlayer)
                    .accessibilityHidden(overPlayer)
                    if tab == .library {
                        libraryPage
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(theme.background.ignoresSafeArea(edges: .bottom))
                            // Swipe from the left edge to go back, following the finger (owner, 2026-12-09).
                            .edgeSwipeBack(progress: $libraryBack) { go(.now) }
                            .transition(.opacity)
                    }
                    if settingsMounted {
                        // Its "‹ Now" closes it, the same as the gear.
                        SettingsView(spotifyManager: spotifyManager, bleManager: bleManager, visible: settingsOpen)
                            .environment(\.tabPage, { setSettings(false) })
                            // Swipe from the left edge closes it; the cover flies home from wherever the card is.
                            .onPreferenceChange(SettingsAtRootKey.self) { settingsAtRoot = $0 }
                            .edgeSwipeBack(progress: $settingsBack, enabled: settingsAtRoot, slidesOut: false) {
                                setSettings(false)
                            }
                            .environment(\.coverFlight, CoverFlight(namespace: coverNS, atCard: coverAtCard, flying: coverFlying,
                                                                   // The card keeps the old picture until the box starts
                                                                   // drawing the new one (owner, 2026-12-06: it showed the
                                                                   // new one, flipped, then showed it again).
                                                                   front: (swapBack != nil ? swapFront : nil) ?? shownImage,
                                                                   back: backImage,
                                                                   onFlip: { coverTapped() }, turns: flipTurns,
                                                                   glow: ledGlow.color, glowRainbow: ledGlow.rainbow,
                                                                   // A GIF on the box keeps moving on the card.
                                                                   animation: shownIsPhoto ? bleManager.playingAnimation : nil,
                                                                   animationLoop: bleManager.animLoopCount,
                                                                   animationLoopSeconds: bleManager.animLoopSeconds))
                            // Always built, only faded: nothing moves under the flying cover and nothing is built
                            // while it flies (owner, 2026-12-09: "the settings transition still isn't smooth").
                            .opacity(settingsOpen ? 1 : 0)
                            .allowsHitTesting(settingsOpen)
                            .accessibilityHidden(!settingsOpen)
                    }
                }
            }
            .coordinateSpace(name: "coverFlight")
            .onPreferenceChange(CoverFrameKey.self) { coverFrames = $0 }
            // The cover's copy while it flies between the player and Settings' box card.
            .overlay(alignment: .topLeading) {
                if coverFlying, let housing = theme.housing {
                    // The whole box (case, cover, the picture behind) drawn once at a fixed size and scaled to
                    // wherever it is between the player and the card, so it moves as one piece.
                    let rect = flightRect
                    GeometryReader { g in
                        BoxUnit(housing: housing, side: Self.flyerSide, linked: bleManager.isConnected,
                                front: swapFront ?? shownImage, back: nil,
                                glow: ledGlow.color, glowRainbow: ledGlow.rainbow,
                                animation: shownIsPhoto ? bleManager.playingAnimation : nil,
                                animationLoop: bleManager.animLoopCount,
                                animationLoopSeconds: bleManager.animLoopSeconds)
                            .scaleEffect(g.size.width / Self.flyerSide, anchor: .topLeading)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .animation(flightGlide, value: rect)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                } else if coverFlying, let image = swapFront ?? shownImage {
                    Group {
                        if let gif = bleManager.playingAnimation, shownIsPhoto, !reduceMotion {
                            AnimatedImageView(image: gif, pixelated: true, restartKey: bleManager.animLoopCount,
                                              loopSeconds: bleManager.animLoopSeconds)
                        } else {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                        .frame(width: flightRect.width, height: flightRect.height)
                        .clipShape(RoundedRectangle(cornerRadius: coverAtCard ? 2 : theme.artCornerRadius))
                        .offset(x: flightRect.minX, y: flightRect.minY)
                        .animation(flightGlide, value: flightRect)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                // Quiet's signature: the cover's glow behind the big cover (normal layout only; nerd
                // mode's small corner cover would light the wrong place).
                if theme.ambientArt && !layoutNerd {
                    AmbientArt(image: swapFront ?? shownImage)
                        .transition(.opacity)
                }
            }
            .overlay {
                ResultPopups(
                    // The "new" / "cache" words are a developer-lights thing (owner, 2026-11-23).
                    drawn: bleManager.lightStyle == .developer ? bleManager.drawnPopup : nil,
                    photoUp: bleManager.photoHold,
                    nerd: layoutNerd,
                    area: geo.size
                )
            }
        }
        .sheet(isPresented: $showPhotos) {
            PhotoLibraryView(
                onPicked: { item in showPhoto(item) },
                onChoose: { jpeg in
                    PhotoLibrary.shared.add(jpeg)  // to the front of the list
                    sendPhoto(jpeg)
                },
                onGIF: { choice in sendGIF(choice) }
            )
            .environment(\.theme, theme)
            .preferredColorScheme(theme.colorScheme)
        }
        .alert(photoErrorIsGIF ? "GIF" : "Photo", isPresented: Binding(
            get: { photoError != nil },
            set: { if !$0 { photoError = nil; photoErrorIsGIF = false } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photoError ?? "")
        }
        .onAppear {
            // Build Settings once the launch has settled, so its first opening is as smooth as the rest.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { settingsMounted = true }
            shownImage = Self.decode(bleManager.currentAlbumArt)
            shownIsPhoto = bleManager.photoHold
            if !shownIsPhoto { songImage = shownImage }
            photoImage = Self.decode(backPictureJPEG)
            if layoutNerd != compactOn {
                layoutNerd = compactOn
            }
        }
        .onChange(of: nerdOn) { _ in
            applyMode(compactOn)
        }
        .onChange(of: footerSecondary) { holdNote($0) }
        // The names for the song-name band, even for a cover sent before this launch.
        .task(id: spotifyManager.currentTrack?.id) {
            if let t = spotifyManager.currentTrack {
                bleManager.noteSongNames(trackId: t.id, title: t.name,
                                         artist: t.artists.map(\.name).joined(separator: ", "), playing: true)
            }
        }
        .onChange(of: layoutNerd) { on in
            if !on { liveReady = false; return }
            if settingsOpen {
                var cut = Transaction()
                cut.disablesAnimations = true
                withTransaction(cut) { liveReady = true }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.45)) {
                if layoutNerd { withAnimation(.easeOut(duration: 0.2)) { liveReady = true } }
            }
        }
        .onChange(of: bleManager.currentAlbumArt) { newData in
            // During a fresh send this is the picture being sent: hold it until the board confirms.
            // A send that replaced another one mid-way keeps the stage at .preparingFresh (no stage
            // change for the handler below to see), so the pending picture is updated here; before,
            // the old one stayed pending and the front / back cards landed on the wrong pictures.
            guard bleManager.sendStage != .preparingFresh else {
                pendingImage = Self.decode(newData)
                return
            }
            shownImage = Self.decode(newData)
            pendingImage = nil
            // Photos always arrive through a fresh send, so anything here is a song cover.
            shownIsPhoto = false
            songImage = shownImage
        }
        .onChange(of: bleManager.lastPhotoJPEG) { _ in
            photoImage = Self.decode(backPictureJPEG)
        }
        .onChange(of: bleManager.lastGIFPoster) { _ in
            photoImage = Self.decode(backPictureJPEG)
        }
        .onChange(of: bleManager.lastPictureIsGIF) { _ in
            photoImage = Self.decode(backPictureJPEG)
        }
        .onChange(of: shownIsPhoto) { isPhoto in
            guard !isPhoto else { wordsHeldSince = nil; return }
            let since = Date()
            wordsHeldSince = since
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                if wordsHeldSince == since { wordsHeldSince = nil }  // nothing ever came: never hide them for good
            }
        }
        .onChange(of: bleManager.drawnAt) { drawn in
            // The cover is on the box: its green light lasts `songTextDelayMs`; no WORDS 1.5 s after that = show anyway.
            guard let held = wordsHeldSince, let drawn, drawn >= held else { return }
            let wait = Double(BLEManager.songTextDelayMs) / 1000 + 1.5
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                if wordsHeldSince == held { wordsHeldSince = nil }
            }
        }
        .onChange(of: bleManager.lastWordsAt) { at in
            if let held = wordsHeldSince, at > held { wordsHeldSince = nil }
        }
        .onChange(of: shownImage) { _ in
            // The front now shows what the board drew: the swap's stand-ins are no longer needed.
            endSwap()
        }
        .onChange(of: photoError) { error in
            if error != nil { queuedFlips = 0; endSwap() }
        }
        .onChange(of: bleManager.transitionStart?.id) { _ in
            // The box starts drawing the flipped picture: the old one goes behind now, as the front changes.
            if swapFront != nil, swapBack == nil {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { swapBack = shownImage }
                // The box spins for exactly as long as the new picture's transition takes on it (owner,
                // 2026-12-06: "as long as it takes from the photo to switch"). Longer transitions spin
                // more times rather than one slow turn: about one turn per 0.9 s, 1 to 8 turns, so each
                // spin keeps a similar speed. At least 0.4 s so a quick one doesn't snap. A timed curve,
                // so the spin starts and ends with the transition.
                if !reduceMotion {
                    let start = bleManager.transitionStart
                    var seconds = Double(start?.expectedMs ?? 0) / 1000
                    if seconds <= 0, let index = start?.index, let info = TransitionCatalog.info(id: index) {
                        seconds = info.duration / max(0.25, Double(start?.speedPercent ?? 100) / 100)
                    }
                    if seconds <= 0 { seconds = 0.8 }
                    seconds = min(12, max(0.4, seconds))
                    let turns = min(8.0, max(1.0, (seconds / 0.9).rounded()))
                    withAnimation(.timingCurve(0.45, 0, 0.25, 1, duration: seconds)) { flipTurns += 360 * turns }
                }
            }
        }
        .onChange(of: spotifyManager.currentTrack?.id) { _ in
            // While a photo is up, Spotify sends are paused; keep the card behind on the song
            // that is actually playing.
            if shownIsPhoto { loadSongArtForBackCard() }
        }
        // `sendStage` returns to idle on every exit from processTrack (success, error, skip).
        .onChange(of: bleManager.sendStage) { stage in
            stageDidChange(stage)
            stripStageDidChange(stage)
        }
        .onChange(of: bleManager.sendingAnimation) { sending in
            if sending { stripExact = true }
        }
        .onChange(of: bleManager.drawnAt) { at in
            if let at { stripDrawn(at: at) }
        }
        .onChange(of: bleManager.transferProgress) { progress in
            guard bleManager.isTransferring, case .running = stripRun else { return }
            // A GIF's line is its real percentage (owner, 2026-12-03): no time-based creep, just the
            // bytes sent. Covers keep creep + BLE (they are over in about a second).
            let fill = bleManager.sendingAnimation ? min(1, max(0, progress)) : StripTiming.bleFill(progress)
            stripBleFloor = max(stripBleFloor, fill)
        }
        .onChange(of: stripFailed) { failed in
            // The error was dismissed or replaced: drop the red line.
            if !failed, case .ended = stripRun {
                stripRun = .idle
            }
        }
    }

    // MARK: Mode switch

    /// The nerd layout shows only while the feature is on in Settings and the icon is toggled on.
    private var nerdOn: Bool { nerdEnabled && nerdMode }

    /// The compact layout (small cover top left, the Live column below).
    private var compactOn: Bool { nerdOn }

    /// The flying box's drawing size (it is scaled from this; the case is proportional, so it looks the same).
    static let flyerSide: CGFloat = 300

    // MARK: Settings

    /// Where the flying copy is now: the card's box when it flies there (once the card has been laid out), else the player's.
    private var flightRect: CGRect {
        let target = coverAtCard ? coverFrames.card : coverFrames.player
        return target ?? coverFrames.player ?? .zero
    }

    private var flightGlide: Animation? {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.9)
    }

    private func setSettings(_ open: Bool) {
        guard open != settingsOpen else { return }
        if open { settingsBack = 0 }
        if open && !settingsMounted {
            // Not built yet (opened in the first moments after launch): build it, then open on the next frame.
            settingsMounted = true
            DispatchQueue.main.async { setSettings(true) }
            return
        }
        let flies = !reduceMotion && shownImage != nil
        // The copy starts where the cover is now; both places are laid out, so it can.
        coverAtCard = !open
        coverFlying = flies
        // One soft spring for everything (owner, 2026-12-05: "smoother"): the player settles back and fades,
        // Settings rises in, and the cover glides into the card's case, all on the same curve.
        let glide: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.9)
        if open {
            withAnimation(glide) { settingsOpen = true }
        }
        DispatchQueue.main.async {
            withAnimation(glide) {
                coverAtCard = open
                // Closing: Settings goes as the cover leaves its card.
                if !open { settingsOpen = false }
            }
            // Settings closes back to the main screen, not Live (owner, 2026-12-06). Switched once the cover has
            // landed on the card, with no animation, while the player is hidden: switching it during the flight
            // re-laid the whole player (and tore down Live's log) under the moving cover, which stuttered
            // (owner, 2026-12-08: "live mode to settings is glitchy"). Live from the header turns it back on.
            // The copy is dropped only once the spring has settled (~0.8 s), so the real cover takes over in place.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                if coverAtCard == open { coverFlying = false }
                if open && settingsOpen && nerdMode {
                    var cut = Transaction()
                    cut.disablesAnimations = true
                    withTransaction(cut) { nerdMode = false }
                }
            }
        }
    }

    /// Moves the layout to `on`: one layout whose pieces move and resize (the cover shrinks into the
    /// corner, title and controls slide beside it, the live details fade in under them), not two
    /// screens swapping. Every piece is always in the tree; nothing is inserted or removed, so nothing
    /// from the other mode can linger and take space. Springs are interruptible, so toggling again
    /// mid-way just retargets. Reduce Motion: a quick dip to the background and a cut.
    private func applyMode(_ on: Bool) {
        // Hidden under Settings: nothing to watch, so no animation to stutter.
        if settingsOpen {
            var cut = Transaction()
            cut.disablesAnimations = true
            withTransaction(cut) { layoutNerd = on }
            return
        }
        guard reduceMotion else {
            withAnimation(ModeMotion.spring) { layoutNerd = on }
            return
        }
        modeGen &+= 1
        let gen = modeGen
        withAnimation(.easeOut(duration: ModeMotion.reducedHalf)) { playerOpacity = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + ModeMotion.reducedHalf) {
            guard gen == modeGen else { return }
            var cut = Transaction()
            cut.disablesAnimations = true
            withTransaction(cut) { layoutNerd = on }
            withAnimation(.easeIn(duration: ModeMotion.reducedHalf)) { playerOpacity = 1 }
        }
    }

    // MARK: Send state

    private func stageDidChange(_ stage: SendStage) {
        switch stage {
        case .preparingFresh:
            // `processTrack` sets the stage and the new art in the same turn, so the art is
            // already current here, even on a retry that sends identical bytes.
            pendingImage = Self.decode(bleManager.currentAlbumArt)
            pendingSinceLogID = bleManager.transferLog.last?.id
        case .idle:
            guard let pending = pendingImage else { return }
            let last = bleManager.transferLog.last
            // A song's cache-hit entry is not this fresh send; a photo's is (photos always go
            // through this pending path, from the card or sent).
            let succeeded = last.map { $0.id != pendingSinceLogID && (!$0.cacheHit || $0.outcome == "photo" || $0.outcome == "gif") } ?? false
            // Nothing to mirror without a display: show the song's cover rather than a stale one.
            if succeeded || !bleManager.isConnected {
                shownImage = pending
                shownIsPhoto = bleManager.photoHold
                if !shownIsPhoto { songImage = pending }
            }
            pendingImage = nil
            pendingSinceLogID = nil
        case .checking:
            // A song send starts: a photo (or cover) still pending from a send it cut off never
            // reached the display, so it must not land when this one ends.
            pendingImage = nil
            pendingSinceLogID = nil
        }
    }

    /// Starts the strip's run when a send begins and resolves it (done / ended) when it stops.
    private func stripStageDidChange(_ stage: SendStage) {
        if stage != .idle {
            if case .running = stripRun { return }
            stripRun = .running(start: Date())
            stripSinceLogID = bleManager.transferLog.last?.id
            stripBleFloor = 0
            stripExact = bleManager.sendingAnimation
            stripToken &+= 1
            return
        }
        let succeeded = bleManager.transferLog.last.map { $0.id != stripSinceLogID } ?? false
        endStripRun(at: Date(), succeeded: succeeded)
    }

    /// The board said DRAWN: its LED is green right now, so the line turns green at the same moment
    /// (the send itself only returns after the board's SD save, ~0.4 s later).
    private func stripDrawn(at date: Date) {
        endStripRun(at: date, succeeded: true)
    }

    private func endStripRun(at now: Date, succeeded: Bool) {
        guard case .running(let start) = stripRun else { return }
        let creep = stripExact ? 0
            : (reduceMotion ? StripTiming.creepCeiling : StripTiming.creep(now.timeIntervalSince(start)))
        let reached = min(1, max(creep, stripBleFloor))
        stripRun = succeeded ? .finished(at: now, from: reached) : .ended(at: now, from: reached)
        stripToken &+= 1
        let token = stripToken
        // Consumer lights: back to the song colour when the box's green starts fading into it.
        let settle = bleManager.lightStyle == .consumer && succeeded ? StripTiming.consumerGreenHold : StripTiming.settleAfter
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            guard token == stripToken else { return }
            // A failed send stays red (like the board's LED) until the next send or the error clears.
            if case .ended = stripRun, stripFailed { return }
            stripRun = .idle
        }
    }

    /// The last send failed: the Spotify side reports it, or the photo alert is up.
    private var stripFailed: Bool {
        spotifyManager.pollStatus == "Display transfer failed" || photoError != nil
    }

    private var header: some View {
        StatusHeader(
            spotifyOn: spotifyManager.isAuthenticated,
            displayOn: bleManager.isConnected,
            extras: HeaderExtras(
                nerdEnabled: nerdEnabled,
                // Only one page square is lit: while Settings is open it is the gear, never Live (owner, 2026-12-05).
                nerdMode: nerdMode && !overPlayer,
                settingsOpen: settingsOpen,
                libraryOpen: tab == .library,
                onToggleNerdMode: {
                    // From Settings, Live takes the lower area (and stays on).
                    // Live is laid out (and its log built) while Settings still covers it, then the cover flies
                    // to Live's corner once it has been measured (owner, 2026-12-09: Settings to Live glitchy).
                    if tab == .library {
                        nerdMode = true
                        go(.now)
                    } else if settingsOpen {
                        var cut = Transaction()
                        cut.disablesAnimations = true
                        withTransaction(cut) { nerdMode = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { setSettings(false) }
                    } else {
                        nerdMode.toggle()
                    }
                }
            ),
            problem: bleManager.isConnected && stripFailed,
            onLibrary: { go(tab == .library ? .now : .library) },
            // While Settings is open the song's title, bar and controls sit small up here, next to the box and
            // the Live square (owner, 2026-12-09: "at the top top top").
            // Owner, 2026-12-09: skip / pause in the middle, the status bar under all the icons, no song name.
            center: spotifyManager.isAuthenticated ? AnyView(
                HeaderMiniControls(spotifyManager: spotifyManager, photoUp: bleManager.photoHold, onPhoto: backToSpotify)
                    .modifier(DropIn(shown: overPlayer, reduceMotion: reduceMotion))
                    .allowsHitTesting(overPlayer)
                    .accessibilityHidden(!overPlayer)
            ) : nil,
            underline: spotifyManager.isAuthenticated ? AnyView(
                HeaderMiniBar(clock: spotifyManager.currentTrack == nil ? nil : spotifyManager.songClock,
                              color: ledGlow.color ?? theme.spotify)
                    .modifier(DropIn(shown: overPlayer, reduceMotion: reduceMotion))
            ) : nil,
            // Transitions and brightness live in Settings (owner, 2026-12-05).
            onOpen: { panel in
                guard panel == .settings else { onOpen(panel); return }
                if tab == .library {
                    // From the Library straight to Settings: the Library fades as Settings comes.
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : FluidSpring.move) { tab = .now }
                }
                setSettings(!settingsOpen)
            }
        )
    }

    // MARK: Photos

    /// Loads the picked photo, squares it (off the main thread, so the screen never stalls) and sends it.
    private func showPhoto(_ item: PhotosPickerItem) {
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                photoError = "Could not read that photo."
                return
            }
            // A moving GIF picked on the Photos tab plays as a GIF (and is kept on the box), not as a still.
            if AnimationPrep.isAnimatedGIF(data) {
                if let made = await Task.detached(priority: .userInitiated, operation: { AnimationPrep.fromOwnGIF(data) }).value {
                    sendGIF(.video(made))
                } else {
                    showGIFError("Could not read that GIF.")
                }
                return
            }
            let jpeg = await Task.detached(priority: .userInitiated) {
                PhotoPrep.squareJPEG(fromPhotoData: data)
            }.value
            guard let jpeg else {
                photoError = "Could not read that photo."
                return
            }
            // Saved on the phone (Photos page) and, by the send, on the keychain's card.
            PhotoLibrary.shared.add(jpeg)
            sendPhoto(jpeg)
        }
    }

    /// Same path as an upload: `BLEManager.sendPhoto(jpeg:)`.
    private func sendPhoto(_ jpeg: Data) {
        gifTask?.cancel()  // a GIF still downloading must not land over this photo
        Task {
            do {
                try await bleManager.sendPhoto(jpeg: jpeg)
            } catch is CancellationError {
            } catch {
                photoError = error.localizedDescription
            }
        }
    }

    /// Shows a GIF on the keychain (BLE_PROTOCOL 1.25). Like a photo it pauses Spotify until the cover is
    /// tapped. GIPHY GIFs are downloaded here each time (never stored, GIPHY's terms). A newer GIF cancels
    /// one still downloading, so the last one tapped is the one shown.
    private func sendGIF(_ choice: GifChoice) {
        gifTask?.cancel()
        switch choice {
        case .giphy(let gif):
            gifTitle = gif.title
            gifFromVideo = false
        case .video:
            gifTitle = nil
            gifFromVideo = true
        case .saved(let item):
            gifTitle = item.giphy?.title
            gifFromVideo = item.giphy == nil
        }
        gifTask = Task {
            do {
                let animation: KeychainAnimation
                switch choice {
                case .video(let made):
                    animation = made
                case .saved(let item):
                    animation = try await GifLibrary.shared.animation(for: item)
                case .giphy(let gif):
                    let data = try await GiphyClient.download(gif)
                    try Task.checkCancellation()
                    guard let built = await Task.detached(priority: .userInitiated, operation: {
                        AnimationPrep.fromGIF(data)
                    }).value else {
                        showGIFError("Could not read that GIF.")
                        return
                    }
                    animation = built
                }
                try Task.checkCancellation()
                try await bleManager.sendAnimation(animation)
                // Shown: it goes to the front of Recent on the GIFs tab (where it can be starred).
                switch choice {
                case .giphy(let gif): GifLibrary.shared.addGiphy(gif)
                case .video(let made): GifLibrary.shared.addVideo(made)
                case .saved(let item): GifLibrary.shared.moveToFront(item)
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                showGIFError(error.localizedDescription)
            }
        }
    }

    /// Cover tap after a GIF: the keychain shows it again from its memory (or it is re-sent).
    private func showGIFAgain() {
        gifTask?.cancel()
        gifTask = Task {
            do {
                try await bleManager.showLastAnimationAgain()
            } catch is CancellationError {
            } catch {
                showGIFError(error.localizedDescription)
            }
        }
    }

    /// The picture for the card behind the song: the last GIF's first frame or the last photo, whichever
    /// a cover tap would bring back.
    private var backPictureJPEG: Data? {
        bleManager.lastPictureIsGIF ? bleManager.lastGIFPoster : bleManager.lastPhotoJPEG
    }

    private func showGIFError(_ message: String) {
        photoErrorIsGIF = true
        photoError = message
    }

    /// Takes the uploaded photo off the display and goes back to the current Spotify cover. The song is
    /// already known and its cover is on the keychain's card, so it is drawn straight away (no Spotify
    /// lookup first); the board picks one of the switched-on transitions and the cover here mirrors it.
    private func backToSpotify() {
        gifTask?.cancel()  // a GIF still downloading must not land over the song
        bleManager.endPhotoHold()
        Task { await spotifyManager.showCurrentSongAgain(bleManager: bleManager) }
    }

    /// Cover tap: a photo is up -> back to Spotify; otherwise show the last uploaded photo again
    /// (nothing happens when no photo was uploaded since the app was opened). Either way the keychain
    /// plays a random switched-on transition and the cover here plays the same one (the mirror).
    private func coverTapped() {
        if swapFront != nil {
            // The last flip has not landed on the box yet: remember this one and do it after.
            queuedFlips = (queuedFlips + 1) % 2
            return
        }
        let coming = backImage
        // A GIF up flips back to the music like a photo (owner, 2026-12-06: a tap only replayed it);
        // the replay square on the cover plays it again.
        if bleManager.photoHold {
            backToSpotify()
        } else if bleManager.lastPictureIsGIF, bleManager.canShowGIFAgain {
            showGIFAgain()
        } else if let jpeg = bleManager.lastPhotoJPEG {
            sendPhoto(jpeg)
        } else {
            return
        }
        // The front follows the keychain's transition (the mirror); the card behind takes the old picture
        // when that transition starts (`bleManager.transitionStart`), not before, so the same picture is
        // never in front and behind at once.
        swapFront = coming
        swapGen &+= 1
        let gen = swapGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            // Never confirmed (lost connection, dropped send): put the cards back.
            if gen == swapGen { endSwap() }
        }
    }

    private func endSwap() {
        guard swapBack != nil || swapFront != nil else { return }
        swapGen &+= 1
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            swapBack = nil
            swapFront = nil
        }
        // A tap made while that one landed: flip again now.
        if queuedFlips != 0 {
            queuedFlips = 0
            DispatchQueue.main.async { coverTapped() }
        }
    }

    /// The picture that is not on the display: the song cover while a photo is up, otherwise the
    /// last photo (nil until one was uploaded since the app was opened). During a tap swap, the
    /// picture that was in front.
    private var backImage: UIImage? {
        swapBack ?? (shownIsPhoto ? songImage : photoImage)
    }

    /// Downloads the playing song's cover for the card behind a photo (no BLE involved).
    private func loadSongArtForBackCard() {
        guard let track = spotifyManager.currentTrack,
              let urlString = track.album?.images.first?.url,
              let url = URL(string: urlString) else { return }
        let trackID = track.id
        Task { @MainActor in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  spotifyManager.currentTrack?.id == trackID,
                  shownIsPhoto else { return }
            songImage = image
        }
    }

    // MARK: Layout

    /// One layout for both modes, so switching moves and resizes the same pieces (`applyMode`):
    /// - normal (Figma "Now"): the mini box centred; under it, left-aligned in its width, the status
    ///   line, title, song bar, controls and the transition / brightness chips;
    /// - nerd: the cover small in the top-left corner with title and controls beside it, the thin line
    ///   under that row, and the live details right under it (then cache history and the session log).
    /// The cover row switches between a vertical and a horizontal stack (`AnyLayout` keeps each
    /// piece's identity, so it animates instead of being replaced). The mode's own extras (status line,
    /// chips, nerd log) are always present and only collapse to zero height and fade. The song bar is
    /// drawn in both places (in the column, or full width in nerd mode); the other one is collapsed.
    private func player(size: CGSize, scrolls: Bool) -> some View {
        let nerd = layoutNerd
        let bigSide = ArtMetrics.side(for: size, margin: theme.margin, accessibilityText: scrolls)
        let nerdSide = ArtMetrics.nerdSide(for: size)
        // The mini box (ring + case) is taller than wide: a slightly smaller slot keeps the
        // column the same height as the bare cover's.
        let artSlot = theme.housing == nil ? bigSide : (bigSide * KeychainMetrics.slotShare).rounded(.down)
        let column = theme.housing == nil ? bigSide : KeychainMetrics.caseWidth(for: artSlot)
        let nerdLowerMax: CGFloat? = nerd ? (scrolls ? nil : CGFloat.infinity) : 0
        let row = nerd
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .center, spacing: 0))
        return VStack(spacing: 0) {
            Spacer(minLength: nerd ? 2 : ArtMetrics.topGap(for: size))
                .frame(maxHeight: nerd ? 2 : CGFloat.infinity)
            row {
                art(side: nerd ? nerdSide : artSlot)
                    .frame(maxWidth: nerd ? nil : CGFloat.infinity, alignment: .center)
                    // Launch: the cover grows into place as the intro's logo flies to the corner.
                    .scaleEffect(introHidesApp ? 0.86 : 1)
                    .opacity(introHidesApp ? 0 : 1)
                    .animation(introHidesApp || reduceMotion ? nil : ModeMotion.spring.delay(0.05), value: introHidesApp)
                trackBlock(column: column, nerdSide: nerdSide)
                    // ...and the words and controls rise in a beat later, like the Live switch's lower area.
                    .offset(y: introHidesApp && !reduceMotion ? 28 : 0)
                    // Settings / Library opening: they sink away first, then the header's small ones drop in
                    // (owner, 2026-12-09: "the music ui goes down and then on the top of screen it appears coming
                    // down"). The cover is not moved: it flies to Settings' card from where it is.
                    .offset(y: overPlayer && !reduceMotion ? 36 : 0)
                    .animation(reduceMotion ? nil : FluidSpring.move, value: overPlayer)
                    .opacity(introHidesApp ? 0 : 1)
                    .animation(introHidesApp || reduceMotion ? nil : ModeMotion.spring.delay(0.16), value: introHidesApp)
            }
            .frame(maxWidth: .infinity, alignment: nerd ? .leading : .center)
            // Nerd mode's full-width line under the cover row.
            strip(nerd: true)
                .padding(.top, 4)
                .opacity(nerd ? 1 : 0)
                .frame(height: nerd ? nil : 0, alignment: .top)
                .clipped()
                .accessibilityHidden(!nerd)
            normalLowerBlock(column: column)
                .opacity(nerd ? 0 : 1)
                .animation(nerd ? ModeMotion.lowerExit : ModeMotion.lowerEnter, value: nerd)
                .frame(height: nerd ? 0 : nil, alignment: .top)
                .clipped()
                .allowsHitTesting(!nerd)
                .accessibilityHidden(nerd)
            nerdLowerBlock(size: size, scrolls: scrolls)
                .padding(.top, 6)
                .opacity(nerd ? 1 : 0)
                .animation(nerd ? ModeMotion.lowerEnter : ModeMotion.lowerExit, value: nerd)
                .frame(maxHeight: nerdLowerMax, alignment: .top)
                .clipped()
                .allowsHitTesting(nerd)
                .accessibilityHidden(!nerd)
            Spacer(minLength: nerd ? 0 : 8)
                .frame(maxHeight: nerd ? 0 : CGFloat.infinity)
        }
        .padding(.horizontal, theme.margin)
        .frame(maxWidth: .infinity, maxHeight: scrolls ? nil : CGFloat.infinity, alignment: .top)
    }

    /// Normal: status line, title, song bar and controls, left-aligned under the mini box (Figma).
    /// Nerd: title and controls beside the small cover (smaller text, the controls centred there).
    /// While a photo or GIF is up the song bar fades and play/pause becomes a photo button that goes back
    /// to the music (owner, 2026-12-06: no "Back to the music" button); with nothing playing the empty
    /// square says so instead of the title.
    private func trackBlock(column: CGFloat, nerdSide: CGFloat) -> some View {
        let nerd = layoutNerd
        let textScale = nerd ? ArtMetrics.compactTextScale : 1
        // Nothing playing: "Open Spotify" takes the controls' place (owner, 2026-12-05).
        let openSpotify = !nerd && coverIsEmpty
        let hidePlayer = !nerd && bleManager.photoHold
        return VStack(alignment: .leading, spacing: 0) {
            NowStatusLine(text: statusLine.text, color: ledGlow.color ?? theme.inkSoft, trailing: statusLine.trailing,
                          rainbow: ledGlow.rainbow)
                .padding(.top, 16)
                .opacity(nerd ? 0 : 1)
                .frame(height: nerd ? 0 : nil, alignment: .top)
                .clipped()
                .accessibilityHidden(nerd)
            // Drawn once at its normal size and scaled as a picture (owner, 2026-11-23: the text was
            // still "funky"). Resizing the font instead re-wrapped and redrew the words at every step of
            // the switch; a scale keeps them identical, only smaller or bigger. `ScaleLayout` reports the
            // scaled size so the column around it stays exact.
            // Owner's Figma (2026-12-05): the status line, the bar right under it with the times, then the
            // title. While a photo or GIF is up the bar keeps its space (only fades), so nothing moves.
            strip(nerd: false)
                // A problem (no box, Spotify trouble) takes the song bar's place on its own line, so nothing
                // below moves (owner, 2026-12-06: "not connected to display" popped on and off and moved things).
                .opacity(songLineNote != nil ? 0 : 1)
                .overlay(alignment: .leading) {
                    if let note = songLineNote {
                        Text(note)
                            .themeText(.footnote)
                            .foregroundStyle(theme.inkSoft)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: songLineNote)
                .padding(.top, 10)
                // The song bar and its times stay while a photo or GIF is up: the music keeps playing
                // (owner, 2026-12-06).
                .opacity(nerd ? 0 : 1)
                .frame(height: nerd ? 0 : nil, alignment: .top)
                .clipped()
                .accessibilityHidden(nerd)
            HStack(alignment: .top, spacing: 8) {
                ScaleLayout(scale: textScale) {
                    TrackInfo(title: trackTitle, subtitle: trackSubtitle, compact: nerd, leading: true)
                        .scaleEffect(textScale, anchor: .topLeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Tapping the title or artist puts them on the box's cover, or takes them off (owner, 2026-12-06).
                .contentShape(Rectangle())
                .onTapGesture { if songTextAvailable { toggleSongText() } }
                if songTextAvailable && !nerd {
                    HeaderSquare(symbol: "textformat", label: "Song name on the cover",
                                 selected: bleManager.songTextButtonOn) { toggleSongText() }
                        .accessibilityValue(bleManager.songTextButtonOn ? "On" : "Off")
                        .accessibilityHint("Shows the title and artist over the cover on your box")
                        .transition(.opacity)
                }
            }
                .padding(.top, nerd ? 0 : 16)
            ZStack {
                PlaybackControls(spotifyManager: spotifyManager, compact: nerd, photoUp: bleManager.photoHold,
                                 onPhoto: backToSpotify)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .opacity(openSpotify ? 0 : 1)
                    .allowsHitTesting(!openSpotify)
                    .accessibilityHidden(openSpotify)
                if openSpotify {
                    OpenSpotifyButton()
                        .transition(.opacity)
                }
            }
            // Controls a little lower (owner, 2026-12-05).
            .padding(.top, nerd ? 2 : 24)
        }
        .frame(width: nerd ? nil : column)
        .frame(maxWidth: nerd ? CGFloat.infinity : nil, minHeight: nerd ? nerdSide : nil, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hidePlayer)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: openSpotify)
    }

    /// Normal mode under the controls: empty now. Problems show on the song bar's line (`songLineNote`), so
    /// nothing under the controls appears and disappears (owner, 2026-12-06).
    private func normalLowerBlock(column: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EmptyView()
        }
        .frame(width: column, alignment: .leading)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: bleManager.photoHold)
    }

    /// Figma: "+ Pixel dissolve ›" (opens the transitions) and "☼ 70% ›" (a small brightness control).
    private var chipsRow: some View {
        HStack(spacing: 8) {
            NowChip(symbol: "sparkle", text: transitionChipValue, hint: "Opens the transitions") {
                onOpen(.transitions)
            }
            .accessibilityLabel("Transition, \(transitionChipValue)")
            NowChip(symbol: "sun.max", text: "\(brightnessPercent)%", hint: "Changes your box's brightness") {
                showBrightness = true
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Brightness, \(brightnessPercent) percent")
        }
        .sheet(isPresented: $showBrightness) {
            BrightnessSheet(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
                .presentationDetents([.height(220)])
                .presentationDragIndicator(.visible)
        }
    }

    /// The box's backlight as people think of it (the board takes 0...255).
    private var brightnessPercent: Int {
        Int((Double(bleManager.brightness) / 255 * 100).rounded())
    }

    /// Same wording as Your box > Transition: the only one switched on, else the one the box played
    /// last, else "Random".
    private var transitionChipValue: String {
        let off = TransitionPrefs.disabledSet(from: disabledTransitionsRaw)
        let on = TransitionCatalog.all.filter { !off.contains($0.id) }
        if on.count == 1 { return on[0].name }
        if on.isEmpty { return "No transition" }
        if let last = bleManager.transitionEvent?.name, !last.isEmpty { return last }
        return "Random"
    }

    /// Nerd mode under the progress line: the live details (first, right under the song and its
    /// controls) + cache history + session log.
    private func nerdLowerBlock(size: CGSize, scrolls: Bool) -> some View {
        NerdLogView(bleManager: bleManager, spotifyManager: spotifyManager, active: layoutNerd && liveReady && !settingsOpen)
            .environment(\.themeTextScale, ArtMetrics.compactTextScale)
        .frame(height: scrolls ? max(300, size.height * 0.6) : nil)
        .frame(maxHeight: scrolls ? nil : CGFloat.infinity, alignment: .top)
    }

    /// The cover, with the other picture (song cover or last photo) peeking out behind it.
    /// Tap: back to Spotify while a photo is up, otherwise the last photo again. The front plays the
    /// keychain's own transition for the swap (mirrored); the back card takes the old picture.
    private func art(side: CGFloat) -> some View {
        let photoUp = bleManager.photoHold
        let canReshow = !photoUp && (bleManager.lastPhotoJPEG != nil || bleManager.canShowGIFAgain)
        // The cover sits in the drawn keychain. No picture peeks out behind it any more (owner, 2026-12-06): a tap
        // swaps photo and song, and the box's flip shows it.
        let housing = theme.housing
        return Group {
            if let housing {
                KeychainHousing(
                    housing: housing,
                    side: side,
                    linked: bleManager.isConnected,
                    // The case shows in Live too (owner, 2026-12-06: "in live mode include the box outline").
                    chrome: true
                ) {
                    stage(side: KeychainMetrics.screenSide(for: side))
                }
                // The whole box is what flies to Settings' card (the cover alone did before).
                .coverFrameSource(card: false)
                .opacity(coverFlying ? 0 : 1)
                // The glow is part of the box: it moves, shrinks into Live and spins with it (owner, 2026-12-06).
                .background(alignment: .center) {
                    SideGlow(color: ledGlow.color, rainbow: ledGlow.rainbow, flashes: glowFlashes,
                             side: KeychainMetrics.caseWidth(for: side))
                }
                .rotation3DEffect(.degrees(flipTurns), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            } else {
                stage(side: side)
                .background(alignment: .center) {
                    SideGlow(color: ledGlow.color, rainbow: ledGlow.rainbow, flashes: glowFlashes, side: side)
                }
                // Crayon: the cover is stuck on a little crooked, like a photo on a page.
                .rotationEffect(.degrees(layoutNerd ? 0 : theme.artTilt))
            }
        }
        // Looking for the box: rings go out from it (Figma "00b").
        .background(alignment: .center) {
            if boxScreen == .off && !layoutNerd {
                PulseRings(side: housing == nil ? side : KeychainMetrics.caseWidth(for: side), color: Color(hex: 0x0A84FF))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: boxScreen)
        .contentShape(Rectangle())
        .onTapGesture { coverTapped() }
        .accessibilityAddTraits(photoUp || canReshow ? .isButton : [])
        .accessibilityHint(
            photoUp ? "Double-tap to go back to Spotify"
                : (canReshow ? (bleManager.lastPictureIsGIF ? "Double-tap to show your last GIF on the display" : "Double-tap to show your last photo on the display") : "")
        )
        .accessibilityAction { coverTapped() }
    }

    /// The glow mirrors the box's status light right now: blue checking, the loading/new colour while
    /// sending, green when it lands; nothing when the light is dark. Never shown as a code.
    private var glowColor: Color? {
        if case .finished = stripRun { return StripColors.done(theme) }
        if case .ended = stripRun, stripFailed { return StripColors.error(theme) }
        switch bleManager.boardLight {
        case .off: return nil
        case .cache: return StripColors.check(theme)
        case .new, .ahead:
            return bleManager.lightStyle == .consumer
                ? StripColors.loading(bleManager.loadingColour, theme) : StripColors.fresh(theme)
        }
    }

    /// What the box's status light shows right now, for the glow behind the art (owner, 2026-12-04: "it
    /// should basically always be mimicking the status LED on the board"): blue while looking for the
    /// phone, the loading colour while a cover comes, green when it lands or nothing plays, then the song
    /// light (cover colour, one colour, slow rainbow, or nothing). Dark when the light is off.
    /// Searching for the phone: the box's light flashes blue, so the glow flashes with it.
    private var glowFlashes: Bool {
        bleManager.statusLedLevel > 0 && !bleManager.isConnected
    }

    /// The LED's colour right now, with the firmware's exact values (`StripColors`, main.cpp LED_RGB_*).
    /// Also the status line's colour (owner, 2026-12-05: "the same color as the led ... so its accurate").
    private var ledGlow: (color: Color?, rainbow: Bool) {
        if bleManager.statusLedLevel == 0 { return (nil, false) }
        if !bleManager.isConnected { return (StripColors.check(theme), false) }  // the searching flash, LED_RGB_BLUE
        if case .ended = stripRun, stripFailed { return (StripColors.error(theme), false) }
        if case .finished = stripRun { return (StripColors.done(theme), false) }
        switch bleManager.boardLight {
        case .new, .ahead, .cache:
            if bleManager.lightStyle == .developer {
                // Developer lights: blue while it checks the card, orange for a cover sent new.
                if case .new = bleManager.boardLight { return (StripColors.fresh(theme), false) }
                return (StripColors.check(theme), false)
            }
            if bleManager.loadingColour == .rainbow { return (nil, true) }
            if bleManager.loadingColour == .none { break }  // no loading light: the song light stays
            return (StripColors.loading(bleManager.loadingColour, theme), false)
        case .off: break
        }
        if spotifyManager.currentTrack == nil && !bleManager.photoHold { return (StripColors.done(theme), false) }
        switch bleManager.songLight {
        case .off: return (nil, false)
        case .rainbow: return (nil, true)
        case .colour: return (StripColors.chosen(bleManager.songLightHex, theme), false)
        case .album: return (StripColors.led(bleManager.albumLightHex, theme), false)
        // The glow holds the first fade colour; the box itself fades through them.
        case .fade: return (StripColors.chosen(bleManager.songFadeHexes.first ?? 0xFFFFFF, theme), false)
        }
    }

    /// The front card: the cover as the keychain shows it, playing the board's transitions.
    private func stage(side: CGFloat) -> some View {
        ArtStage(
            image: shownImage,
            side: side,
            label: artLabel,
            value: artValue,
            event: bleManager.transitionEvent,
            // A GIF on the keychain plays here too, frame for frame (only while it is the front card).
            animation: shownIsPhoto ? bleManager.playingAnimation : nil,
            animationLoop: bleManager.animLoopCount,
            animationLoopSeconds: bleManager.animLoopSeconds
        )
        // Where the cover flies from / back to when Settings opens and closes (no case: the cover alone).
        .background {
            if theme.housing == nil {
                Color.clear.coverFrameSource(card: false)
            }
        }
        .opacity(coverFlying && theme.housing == nil ? 0 : 1)
        // The song's name over the cover, as the box draws it (BLE_PROTOCOL 1.36).
        .overlay {
            if let layout = bleManager.songTextLayout, !shownIsPhoto, boxScreen == nil, wordsHeldSince == nil,
               swapFront == nil {
                // The same colours, place and dim the box gets (BLE 1.37, Settings > Song details).
                SongTextMirror(layout: layout, look: bleManager.songTextLook,
                               style: bleManager.songTextStyle(dark: boxDark), side: side)
                    .id(layout.mask.hashValue)  // a different song's words cross-fade instead of jumping
                    // Comes in and goes out with a fade and a short glide from the edge it sits on (a plain
                    // fade for the whole screen and for Reduce Motion).
                    .transition(songTextTransition)
            }
        }
        // Fades in and out as slowly as the box does (Settings > Song details > Fade; owner: "fade in and out slower").
        // Ease-out like the box's fade: the words are there at once, then settle (owner, 2026-12-09).
        .animation(reduceMotion ? nil : .timingCurve(0.33, 1, 0.68, 1, duration: Double(bleManager.songTextFadeMs) / 1000),
                   value: bleManager.songTextLayout)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: shownIsPhoto)
        // While the box shows its own screen (looking for the phone, or nothing played yet) the cover spot
        // shows that screen too (Figma "0 · Intro"). The stage stays underneath, so transitions keep their view.
        .overlay {
            if let boxScreen {
                BoxScreenMirror(kind: boxScreen, side: side)
                    .transition(.opacity)
            }
        }
        // No text over the cover while a GIF sends (owner, 2026-12-03): the status line shows its progress.
        // Once it plays: only a replay square bottom-right (the "GIF · 2.6 s" tag top-left was removed,
        // owner 2026-12-06).
        .overlay(alignment: .bottomTrailing) {
            if gifIsUp, !layoutNerd, bleManager.canShowGIFAgain {
                Button(action: showGIFAgain) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.72)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                .padding(2)
                .accessibilityLabel("Play the GIF again")
                .transition(.opacity)
            }
        }
    }

    /// A GIF the person chose is on the box right now (not a photo).
    private var gifIsUp: Bool {
        bleManager.photoHold && bleManager.lastPictureIsGIF && !bleManager.photoHoldIsStartup
    }

    /// Nothing is playing and no photo or GIF is up: the empty square (normal mode only).
    private var coverIsEmpty: Bool {
        spotifyManager.currentTrack == nil && !bleManager.photoHold
    }

    /// The box's own screen, when it shows one instead of a picture: not connected = its waiting screen;
    /// connected with nothing playing and no photo up = its "play something" screen.
    private var boxScreen: BoxScreenKind? {
        // A firmware update: the box shows its orange updating screen and percentage, so the app does too.
        if let progress = bleManager.firmwareProgress, bleManager.isConnected {
            return .updating(Int((min(1, max(0, progress)) * 100).rounded(.down)))
        }
        if !bleManager.isConnected { return .off }
        // Just connected (or the box just powered on): it shows its logo until it draws this connection's
        // first cover (owner, 2026-12-06: "app should always reflect what's on board").
        if !bleManager.boardShowsPicture { return coverIsEmpty ? .ready : .boot }
        return coverIsEmpty ? .ready : nil
    }

    /// The mono line under the cover (Figma): where the picture is and how long it took, or what is
    /// happening now in the box's light colour. Marker colour = status only.
    private var statusLine: (text: String, color: Color, trailing: String?) {
        if !bleManager.isConnected {
            return ("Looking for your box", Color(hex: 0x0A84FF), nil)
        }
        if let progress = bleManager.firmwareProgress {
            return ("Updating your box", Color(hex: 0xFF8C00), "\(Int((min(1, max(0, progress)) * 100).rounded(.down)))%")
        }
        if stripFailed {
            return ("Couldn't send the cover", theme.destructive, nil)
        }
        let live = glowColor ?? theme.display
        if bleManager.isTransferring {
            let progress = min(1, max(0, bleManager.transferProgress))
            let pct = Int((progress * 100).rounded())
            // Live speed: bytes handed over so far / time since the send started moving (re-read on every
            // progress update). Nothing until there is a fair sample, rather than a wild first figure.
            var speed: String?
            if let start = transferStartedAt, bleManager.transferTotalBytes > 0 {
                let seconds = Date().timeIntervalSince(start)
                let kb = progress * Double(bleManager.transferTotalBytes) / 1024
                if seconds > 0.15, kb > 2 { speed = "\(Int((kb / seconds).rounded())) KB/s" }
            }
            return ("\(bleManager.sendingAnimation ? "Sending GIF" : "Sending new cover") · \(pct)%", live, speed)
        }
        if bleManager.sendStage != .idle {
            return ("Checking your box…", live, nil)
        }
        if gifIsUp {
            return (bleManager.canShowGIFAgain ? "On your box · tap to go back" : "On your box", theme.display, nil)
        }
        if bleManager.photoHold {
            return ("On your box · tap to go back", theme.display, nil)
        }
        if let last = bleManager.transferLog.last, bleManager.lastTransferResult != nil {
            return ("On your box · " + String(format: "%.1f s", Double(last.totalMs) / 1000), theme.display, nil)
        }
        if coverIsEmpty {
            return ("Found your box", theme.spotify, "Ready")
        }
        return ("Your box is ready", theme.display, nil)
    }

    /// The progress line: under the big cover in normal mode; full width and thinner under the cover
    /// row in nerd mode, with the live details starting right below it.
    private func strip(nerd: Bool) -> some View {
        LiveStrip(
            state: stripState,
            run: stripRun,
            stage: bleManager.sendStage,
            bleFloor: stripBleFloor,
            exactProgress: stripExact,
            failed: stripFailed,
            light: bleManager.boardLight,
            style: bleManager.lightStyle,
            loadingColour: bleManager.loadingColour,
            connected: bleManager.isConnected,
            everConnected: bleManager.everConnected,
            connectedAt: bleManager.connectedAt,
            loadingSince: bleManager.loadingSince,
            thickness: nerd ? ArtMetrics.nerdStripThickness : nil,
            song: spotifyManager.currentTrack == nil ? nil : spotifyManager.songClock,
            songColor: ledGlow.color,
            songRainbow: ledGlow.rainbow
        )
    }

    // MARK: Derived state (read-only views of BLEManager / SpotifyManager)


    private var stripState: StripState {
        StripState.derive(
            isTransferring: bleManager.isTransferring,
            progress: bleManager.transferProgress,
            stage: bleManager.sendStage,
            lastResult: bleManager.lastTransferResult,
            lastEntry: bleManager.transferLog.last
        )
    }

    private static func decode(_ data: Data?) -> UIImage? {
        guard let data else { return nil }
        return UIImage(data: data)
    }

    /// The song's name can go over the cover: a song (not a photo) is up. Always offered (owner, 2026-12-06: the
    /// button was missing): the app's cover shows the band at once; the box draws it too once its firmware says
    /// `CAPS:songtext`.
    private var songTextTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let place = bleManager.songTextEffectivePlace
        let glide: CGFloat = place == .screen ? 0 : (place == .top ? -14 : 14)
        return AnyTransition.opacity.combined(with: AnyTransition.offset(y: glide))
    }

    private var songTextAvailable: Bool {
        !bleManager.photoHold && spotifyManager.currentTrack != nil
    }

    /// The button flips at once; the words fade in on the app and the box together, at the Fade speed set in Song
    /// details. Taps while the last change is still landing queue up like the photo flip (owner, 2026-12-09).
    private func toggleSongText() {
        withAnimation(reduceMotion ? nil : FluidSpring.snap) { bleManager.pressSongTextButton() }
    }

    private var trackTitle: String {
        if !bleManager.isConnected { return "Looking for your box" }
        return spotifyManager.currentTrack?.name ?? "Found your box!"
    }

    private var trackSubtitle: String? {
        if !bleManager.isConnected { return "Keep it close and switched on." }
        guard let track = spotifyManager.currentTrack else { return "Play something on Spotify." }
        let artists = track.artists.map(\.name).joined(separator: ", ")
        return artists.isEmpty ? nil : artists
    }

    private var artLabel: String {
        if bleManager.photoHold {
            return "Photo on display"
        }
        if let album = spotifyManager.currentTrack?.album?.name, !album.isEmpty {
            return "Album art, \(album)"
        }
        return "Album art"
    }

    private var artValue: String {
        if case .sending(let progress) = stripState {
            return "Sending the new cover to the display, \(Int((progress * 100).rounded())) percent"
        }
        return spotifyManager.isPlaying ? "" : "Paused"
    }

    private var footerPrimary: String {
        if case .sending(let progress) = stripState {
            return "\(theme.id.text(.sending)) \(Int((progress * 100).rounded()))%"
        }
        guard bleManager.isConnected else { return theme.id.text(.lookingForDisplay) }
        if let count = bleManager.sdCacheEntryCount {
            return theme.id.countText(count)
        }
        return theme.id.text(.displayReady)
    }

    /// What the song bar's line says instead of the bar: no box (steady, from the connection itself), else the
    /// held problem.
    private var songLineNote: String? {
        if bleManager.pairingProblem != nil { return "Pairing problem: see Settings" }
        if !bleManager.isConnected { return "Not connected to your box" }
        return heldNote
    }

    private func holdNote(_ note: String?) {
        if let note {
            heldNote = note
            heldNoteSince = Date()
            return
        }
        let wait = max(0, 4 - Date().timeIntervalSince(heldNoteSince))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if footerSecondary == nil { heldNote = nil }
        }
    }

    private var footerSecondary: String? {
        if let error = spotifyManager.lastError, !error.isEmpty,
           error != SpotifyDisplayError.notConnected.errorDescription {
            return error
        }
        if let poll = spotifyManager.pollStatus, poll.contains("Rate limited") {
            return "Spotify rate limited \u{2014} retrying soon"
        }
        return nil
    }
}

/// Lays its one child out `1 / scale` times larger and reports `scale` times that size, so a child
/// drawn with the same `.scaleEffect(scale, anchor: .topLeading)` fills exactly the space it reports.
/// `scale` is animatable: during a mode switch the space and the drawing shrink together, frame by frame.
private struct ScaleLayout: Layout {
    var scale: CGFloat
    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    private var safeScale: CGFloat { max(scale, 0.01) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let s = safeScale
        let inner = child.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 / s },
                                                        height: proposal.height.map { $0 / s }))
        return CGSize(width: inner.width * s, height: inner.height * s)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let s = safeScale
        child.place(at: bounds.origin, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width / s, height: bounds.height / s))
    }
}

/// Wraps `content` in a vertical ScrollView only when `enabled` (accessibility text sizes), so the
/// normal layout keeps its centring and nerd mode's log keeps its own scrolling otherwise.
private struct ScrollIf<Content: View>: View {
    let enabled: Bool
    private let content: () -> Content

    init(enabled: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.enabled = enabled
        self.content = content
    }

    var body: some View {
        if enabled {
            ScrollView(.vertical, showsIndicators: false) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Little words that pop up at a random spot when a song cover lands: "new" in the status LED's orange
/// for a fresh send or a cover saved ahead from the queue and shown for the first time; "cache" in its
/// blue for any other cover already on the card (a new song from an album shown before included). Photos never pop anything: album -> photo is silent; photo -> album is the song's
/// cover coming back, so it says "cache". Purely decorative: no hit testing, hidden from VoiceOver
/// (the strip already says the same). Reduce Motion: fade only.
private struct ResultPopups: View {
    /// Published when the board says `DRAWN` (its green light): the word appears right then.
    let drawn: BLEManager.DrawnPopup?
    /// A photo is on the display: nothing pops.
    let photoUp: Bool
    /// Nerd mode shows the same in Live details and the log: nothing pops.
    let nerd: Bool
    let area: CGSize

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popups: [Popup] = []

    private struct Popup: Identifiable {
        let id = UUID()
        let cached: Bool
        let point: CGPoint
        let tilt: Double
        var shown = false
    }

    private static let life = 1.4

    var body: some View {
        ZStack {
            ForEach(popups) { popup in
                Text(popup.cached ? "cache" : "new")
                    .font(.system(size: 40, weight: .black, design: .rounded))
                    .foregroundStyle(popup.cached ? StripColors.check(theme) : StripColors.fresh(theme))
                    .shadow(color: theme.background.opacity(0.9), radius: 3)
                    .rotationEffect(.degrees(popup.tilt))
                    .scaleEffect(popup.shown || reduceMotion ? 1 : 0.6)
                    .opacity(popup.shown ? 1 : 0)
                    .offset(y: popup.shown && !reduceMotion ? -18 : 0)
                    .position(popup.point)
            }
        }
        .frame(width: area.width, height: area.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: drawn?.id) { _ in
            guard !photoUp, !nerd, let drawn else { return }
            switch drawn.kind {
            case .cache: spawn(cached: true)
            case .new: spawn(cached: false)
            case .both:
                // New song, cover already on the card: both words, each at its own random spot.
                spawn(cached: true)
                spawn(cached: false)
            }
        }
    }

    private func spawn(cached: Bool) {
        guard area.width > 120, area.height > 200 else { return }
        let point = CGPoint(
            x: CGFloat.random(in: 60...(area.width - 60)),
            y: CGFloat.random(in: 90...(area.height - 90))
        )
        let popup = Popup(cached: cached, point: point, tilt: Double.random(in: -12...12))
        popups.append(popup)
        let id = popup.id
        // In: quick spring. Out: shorter and quieter than the way in.
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.6)) {
                setShown(id, true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.life) {
            withAnimation(.easeIn(duration: 0.15)) { setShown(id, false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.life + 0.2) {
            popups.removeAll { $0.id == id }
        }
    }

    private func setShown(_ id: UUID, _ shown: Bool) {
        guard let i = popups.firstIndex(where: { $0.id == id }) else { return }
        popups[i].shown = shown
    }
}

/// The picture that is not on the display, tucked behind the cover. It never flips (the front card
/// does): it always draws the picture it is given, so after a swap it shows the other picture at once.
/// (It used to keep its own copy, refreshed from an `onChange`; on iOS that closure could still see the
/// previous picture, so the back card lagged one swap behind and showed the same picture as the front.)
/// The keychain as one piece: the case, the picture on its screen and the picture tucked behind it. The
/// Settings card draws it small, and the copy that flies between Now and Settings draws it at a fixed size
/// and scales, so case, cover and photo move together instead of each on its own (owner, 2026-12-06).
struct BoxUnit: View {
    let housing: Housing
    let side: CGFloat
    let linked: Bool
    let front: UIImage?
    let back: UIImage?
    var glow: Color? = nil
    var glowRainbow = false
    /// Plays the board's transition frames on the screen while one draws (the Settings card, owner
    /// 2026-12-06: its flip "just flips"). The player's own box gets them from `ArtStage`.
    var mirrors = false
    /// A GIF on the box plays on the screen (same parameters as `ArtStage`), so Settings' card and the flying
    /// copy keep it moving (owner, 2026-12-06).
    var animation: UIImage? = nil
    var animationLoop = 0
    var animationLoopSeconds: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let caseWidth = KeychainMetrics.caseWidth(for: side)
        let screen = KeychainMetrics.screenSide(for: side)
        housing(caseWidth: caseWidth, screen: screen)
            .background(alignment: .center) {
                if glow != nil || glowRainbow {
                    SideGlow(color: glow, rainbow: glowRainbow, side: caseWidth)
                }
            }
    }

    private func housing(caseWidth: CGFloat, screen: CGFloat) -> some View {
        KeychainHousing(
            housing: housing,
            side: side,
            linked: linked
        ) {
            Group {
                if mirrors {
                    MirrorScreen(front: front, animation: animation, animationLoop: animationLoop,
                                 animationLoopSeconds: animationLoopSeconds)
                } else if let animation, !reduceMotion {
                    AnimatedImageView(image: animation, pixelated: true, restartKey: animationLoop,
                                      loopSeconds: animationLoopSeconds)
                        .allowsHitTesting(false)
                } else if let front {
                    Image(uiImage: front).resizable().scaledToFill()
                } else {
                    Color(hex: 0x0E0E0C)
                }
            }
            .frame(width: screen, height: screen)
            .clipped()
        }
    }
}

/// A small screen that shows `front`, or the board's transition frames while one is drawing
/// (`TransitionMirror`), so a small copy of the box changes the way the box does.
struct MirrorScreen: View {
    let front: UIImage?
    /// A GIF on the box plays here frame for frame, in step with the box (same parameters as `ArtStage`).
    var animation: UIImage? = nil
    var animationLoop = 0
    var animationLoopSeconds: Double? = nil
    @ObservedObject private var mirror = TransitionMirror.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The playback that is over, so the clock stops ticking once it ends.
    @State private var endedID: UUID?

    var body: some View {
        Group {
            if !reduceMotion, let pb = mirror.playback, pb.rendered != nil, pb.id != endedID,
               Date() < pb.end.addingTimeInterval(0.3) {
                TimelineView(.animation) { timeline in
                    if timeline.date < pb.end, let frame = pb.frame(at: timeline.date) {
                        Image(decorative: frame, scale: 1).resizable().interpolation(.medium)
                    } else {
                        still
                    }
                }
            } else {
                still
            }
        }
        .task(id: mirror.playback?.end) {
            guard let pb = mirror.playback else { return }
            let wait = pb.end.timeIntervalSinceNow + 0.3
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            if !Task.isCancelled { endedID = pb.id }
        }
    }

    @ViewBuilder
    private var still: some View {
        if let animation, !reduceMotion {
            AnimatedImageView(image: animation, pixelated: true, restartKey: animationLoop,
                              loopSeconds: animationLoopSeconds)
                .allowsHitTesting(false)
        } else if let front {
            Image(uiImage: front).resizable().scaledToFill()
        } else {
            Color(hex: 0x0E0E0C)
        }
    }
}

struct PeekCard: View {
    let image: UIImage
    let side: CGFloat

    @Environment(\.theme) private var theme

    /// How far the card sticks out to the right of the cover.
    static func peek(for side: CGFloat) -> CGFloat {
        (side * 0.07).rounded()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.artCornerRadius, style: .continuous)
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: side, height: side)
            .clipped()
            .clipShape(shape)
            .overlay(shape.stroke(theme.ringOff.opacity(0.6), lineWidth: 1))
            .brightness(-0.04)
            .shadow(color: theme.artShadowColor, radius: theme.artShadowRadius, x: 0, y: theme.artShadowY)
    }
}

/// Normal mode's quiet stats line: the last transfer, cache hits and the average fresh send, from
/// this session's transfer log (`BLEManager.transferLog`). The full stats are in Settings.
struct SessionSummary: View {
    let entries: [TransferLogEntry]
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 26) {
            if let last = entries.last {
                cell(
                    value: "\(theme.id.seconds(last.totalMs)) \(theme.id.text(last.cacheHit ? .cachedWord : .freshWord))",
                    label: theme.id.text(.summaryLast)
                )
            }
            if let rate = SessionStats.hitRatePercent(entries) {
                cell(value: "\(rate)%", label: theme.id.text(.summaryHitRate))
            }
            if let avg = SessionStats.averageMs(entries, cacheHit: false) {
                cell(value: theme.id.seconds(avg), label: theme.id.text(.summaryAvgNew))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func cell(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .themeText(.phaseValue)
                .foregroundStyle(theme.inkSoft)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .themeText(.statCaption)
                .foregroundStyle(theme.inkFaint)
                .lineLimit(1)
        }
    }
}

// MARK: - Header

/// The signed-in screen's extra header icon: nerd mode. (Transitions live in Settings.)
struct HeaderExtras {
    /// Settings > Nerd mode is on: the Live square shows.
    let nerdEnabled: Bool
    let nerdMode: Bool
    /// Settings is open over the player: the gear square shows selected.
    var settingsOpen = false
    /// The Library is open over the player: its square shows selected.
    var libraryOpen = false
    let onToggleNerdMode: () -> Void
}

/// Figma top bar (owner, 2026-12-05): the logo on the left, square buttons on the right:
/// [Live, if on in Settings] [Library] [Settings]. The logo's small square is the connection light
/// (green connected, flashing blue while looking for the box, red when a send failed), and tapping the
/// logo switches day / night. No status chip, no day / night button.
struct StatusHeader: View {
    let spotifyOn: Bool
    let displayOn: Bool
    var extras: HeaderExtras? = nil
    /// The last send failed: the logo square is red.
    var problem = false
    /// Opens the Library; nil hides its square (signed-out screen).
    var onLibrary: (() -> Void)? = nil
    var showsSettings = true
    /// In the middle of the row (the small controls while Settings is open).
    var center: AnyView? = nil
    /// Under the whole row (the song's status bar while Settings is open).
    var underline: AnyView? = nil
    let onOpen: (Panel) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.introHidesApp) private var introHidesApp
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true

    var body: some View {
        HStack(spacing: 12) {
            BrandMark(light: light, flashes: !displayOn && !problem, isDark: boxDark) {
                ThemeFade.perform { boxDark.toggle() }
            }
            // A Color.clear here took every point of height it was offered and pushed the whole page down
            // (owner's screenshot, 2026-12-09): the spacer only grows sideways.
            Spacer(minLength: 4)
            // 40 pt hit areas around 34 pt squares: 2 pt spacing draws the squares 8 pt apart.
            HStack(spacing: 2) {
                if let extras, extras.nerdEnabled {
                    HeaderSquare(symbol: "waveform.path.ecg", label: "Live mode, live stats", selected: extras.nerdMode,
                                 action: extras.onToggleNerdMode)
                        .accessibilityValue(extras.nerdMode ? "On" : "Off")
                }
                if let onLibrary {
                    HeaderSquare(symbol: "photo", label: "Library", selected: extras?.libraryOpen ?? false,
                                 action: onLibrary)
                        .accessibilityHint("Photos, GIFs, QR codes and text for your box")
                }
                if showsSettings {
                    HeaderSquare(symbol: "gearshape", label: theme.id.text(.settings),
                                 selected: extras?.settingsOpen ?? false) { onOpen(.settings) }
                }
            }
            .padding(.trailing, -3)
            // Launch: the squares fade in after the logo has started for the corner.
            .opacity(introHidesApp ? 0 : 1)
            .animation(introHidesApp ? nil : .easeOut(duration: 0.3).delay(0.25), value: introHidesApp)
        }
        // In the middle of the screen, over the row: never moves the logo or the squares, never makes the row taller.
        .overlay { if let center { center } }
        // A thin line under the logo and all the squares.
        .overlay(alignment: .bottom) { if let underline { underline.offset(y: 7) } }
        .padding(.top, 4)
    }

    private var light: Color {
        if problem { return theme.destructive }
        if !displayOn { return theme.display }
        return theme.spotify
    }
}

/// One square header button (Figma: a flat square, the icon in ink). `selected` fills it with ink.
struct HeaderSquare: View {
    let symbol: String
    let label: String
    var selected = false
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.uiScale) private var k

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15 * k, weight: .medium))
                .foregroundStyle(selected ? theme.background : theme.ink)
                .frame(width: 34 * k, height: 34 * k)
                .background(RoundedRectangle(cornerRadius: 3).fill(selected ? theme.ink : theme.artSurface))
                .frame(width: 40 * k, height: 44 * k)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "the box" wordmark: a hollow square with a small square inside, and the name. The small square is the
/// connection light (`light`, flashing when `flashes`). Tapping it switches day / night.
struct BrandMark: View {
    var light: Color? = nil
    var flashes = false
    var isDark = true
    var onTap: (() -> Void)? = nil
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.introCovering) private var introCovering
    /// At launch the square lands white (the intro's colour), then fades into the status colour: green
    /// connected, flashing blue while looking (owner, 2026-12-06).
    @State private var lit = true
    @ScaledMetric(relativeTo: .headline) private var baseMark: CGFloat = 19
    @Environment(\.uiScale) private var uiScale
    private var mark: CGFloat { baseMark * uiScale }

    var body: some View {
        if let onTap {
            Button(action: onTap) { content.frame(minHeight: 44).contentShape(Rectangle()) }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel("the box")
                .accessibilityHint("Switches between day and night")
                .accessibilityValue(isDark ? "Night" : "Day")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("the box")
        }
    }

    private var content: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 3).stroke(theme.ink, lineWidth: 2)
                inner
            }
            .frame(width: mark, height: mark)
            .background(Self.reportFrame { IntroTarget(mark: $0) })
            Text("the box")
                .themeText(.sheetTitle)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .fixedSize()
                .background(Self.reportFrame { IntroTarget(word: $0) })
        }
        // The launch intro's logo flies in to this spot; this one shows once it has landed.
        .opacity(introCovering ? 0 : 1)
        .onAppear { if introCovering { lit = false } }
        .onChange(of: introCovering) { covering in
            guard !covering, !lit else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { lit = true }
            }
        }
    }

    /// Tells the launch intro where this piece sits on screen.
    private static func reportFrame(_ make: @escaping (CGRect) -> IntroTarget) -> some View {
        GeometryReader { g in
            Color.clear.preference(key: IntroTargetKey.self, value: make(g.frame(in: .global)))
        }
    }

    @ViewBuilder
    private var inner: some View {
        let side = mark * 0.36
        if !lit {
            RoundedRectangle(cornerRadius: 1)
                .fill(theme.ink)
                .frame(width: side, height: side)
                .offset(x: side * 0.35, y: side * 0.35)
        } else if flashes && !reduceMotion {
            // Same 0.5 s on / off as the box's searching flash.
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let on = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                square(side).opacity(on ? 1 : 0.15)
            }
        } else {
            square(side)
        }
    }

    private func square(_ side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(light ?? theme.ink)
            .frame(width: side, height: side)
            .offset(x: side * 0.35, y: side * 0.35)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: light)
    }
}

/// One status chip: green CONNECTED, blue SENDING, grey NO BOX / NO SPOTIFY. Colour only means status.
struct StatusChip: View {
    let spotifyOn: Bool
    let displayOn: Bool
    var sending = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: (text: String, color: Color) {
        if !spotifyOn { return ("No Spotify", theme.inkFaint) }
        if !displayOn { return ("No box", theme.inkFaint) }
        if sending { return ("Sending", theme.display) }
        return ("Connected", theme.spotify)
    }

    var body: some View {
        let s = state
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1).fill(s.color).frame(width: 6, height: 6)
            Text(s.text)
                .themeText(.statusLabel)
                .foregroundStyle(theme.inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 3).fill(theme.artSurface))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: s.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.text)
    }
}

struct StatusDot: View {
    let on: Bool
    let name: String
    let color: Color
    let showsName: Bool

    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .footnote) private var dotSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 7) {
            StateMarker(filled: on, fillColor: color, ringColor: theme.ringOff, size: dotSize)
            if showsName {
                Text(name)
                    .themeText(.statusLabel)
                    .foregroundStyle(on ? theme.inkSoft : theme.inkFaint)
                    .lineLimit(1)
                    // Four header icons leave little room on a 4.7" phone (Serif's tracked caps).
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(on ? "connected" : "not connected")")
    }
}

// MARK: - Album art

// `ArtStage` (the cover and its transition playback) lives in ArtStage.swift.

/// Drawn stand-in before any cover arrives: the artboards' placeholder art per theme.
struct ArtPlaceholder: View {
    let side: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        let k = side / 300
        ZStack(alignment: .topLeading) {
            theme.artSurface
            switch theme.placeholder {
            case .scribbles:
                scribbles(k: k)
            case .filledRings:
                filledRings(k: k)
            case .hairlineRings:
                hairlineRings(k: k)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func scribbles(k: CGFloat) -> some View {
        let p = theme.artPalette
        return ZStack(alignment: .topLeading) {
            ring(112, 104, 52, width: 16, color: Theme.pick(p, 0), seed: 71, k: k)
            ring(196, 150, 70, width: 14, color: Theme.pick(p, 1), seed: 72, k: k)
            scribble([(46, 212), (85, 199), (120, 203), (158, 218), (200, 234), (235, 226), (258, 212)],
                     width: 15, color: Theme.pick(p, 2), seed: 73, k: k)
            scribble([(60, 58), (78, 71), (87, 92), (86, 116)], width: 13, color: Theme.pick(p, 3), seed: 74, k: k)
            scribble([(224, 68), (213, 84), (210, 101), (214, 118)], width: 12, color: Theme.pick(p, 4), seed: 75, k: k)
            scribble([(84, 254), (216, 254)], width: 11, color: Theme.pick(p, 5), seed: 76, k: k)
        }
        .frame(width: side, height: side)
    }

    private func filledRings(k: CGFloat) -> some View {
        let p = theme.artPalette
        return ZStack(alignment: .topLeading) {
            ring(150, 150, 128, width: 18, color: Theme.pick(p, 0), seed: 81, k: k)
            ring(150, 150, 98, width: 14, color: Theme.pick(p, 1), seed: 82, k: k)
            ring(150, 150, 70, width: 10, color: Theme.pick(p, 2), seed: 83, k: k)
            ring(150, 150, 46, width: 7, color: Theme.pick(p, 3), seed: 84, k: k)
            dot(150, 150, 24, color: Theme.pick(p, 4), k: k)
            dot(150, 150, 5, color: theme.background, k: k)
        }
        .frame(width: side, height: side)
    }

    private func hairlineRings(k: CGFloat) -> some View {
        let ink = Theme.pick(theme.artPalette, 0)
        let rust = Theme.pick(theme.artPalette, 1)
        return ZStack(alignment: .topLeading) {
            ring(150, 150, 115, width: 1, color: ink, seed: 91, k: 1 * k)
            ring(150, 150, 86, width: 1, color: ink, seed: 92, k: k)
            ring(150, 150, 58, width: 1, color: ink, seed: 93, k: k)
            ring(150, 150, 29, width: 1, color: ink, seed: 94, k: k)
            dot(150, 150, 7, color: ink, k: k)
            Rectangle()
                .fill(rust)
                .frame(width: 230 * k, height: 2)
                .position(x: 150 * k, y: 205 * k)
        }
        .frame(width: side, height: side)
    }

    private func ring(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, width: CGFloat, color: Color, seed: UInt64, k: CGFloat) -> some View {
        ThemedStroke(
            shape: WobbleEllipse(amplitude: theme.wobble * 2.2, seed: seed),
            color: color,
            lineWidth: max(1, width * k)
        )
        .frame(width: 2 * r * k, height: 2 * r * k)
        .position(x: cx * k, y: cy * k)
    }

    private func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, color: Color, k: CGFloat) -> some View {
        Circle()
            .fill(color)
            .frame(width: 2 * r * k, height: 2 * r * k)
            .position(x: cx * k, y: cy * k)
    }

    private func scribble(_ points: [(CGFloat, CGFloat)], width: CGFloat, color: Color, seed: UInt64, k: CGFloat) -> some View {
        var unit: [CGPoint] = []
        for point in points {
            unit.append(CGPoint(x: point.0 / 300, y: point.1 / 300))
        }
        return ThemedStroke(
            shape: ScribbleShape(unitPoints: unit, amplitude: theme.wobble * 2.2, seed: seed),
            color: color,
            lineWidth: width * k
        )
        .frame(width: side, height: side)
    }
}

// MARK: - Live strip

/// What the strip says for VoiceOver, the footer and its resting marker. Cached and fresh differ by
/// marker *shape* (filled dot vs hollow ring) as well as colour.
enum StripState: Equatable {
    case idle
    case preparing
    case sending(Double)
    case cached(Int)
    case fresh(Int)

    static func derive(
        isTransferring: Bool,
        progress: Double,
        stage: SendStage,
        lastResult: String?,
        lastEntry: TransferLogEntry?
    ) -> StripState {
        if isTransferring {
            return .sending(min(1, max(0, progress)))
        }
        if stage != .idle {
            return .preparing
        }
        if lastResult != nil, let entry = lastEntry {
            return entry.cacheHit ? .cached(entry.totalMs) : .fresh(entry.totalMs)
        }
        return .idle
    }

    var accessibilityText: String {
        switch self {
        case .idle:
            return "Nothing sent yet"
        case .preparing:
            return "Getting the next cover ready"
        case .sending(let progress):
            return "Sending a new cover, \(Int((progress * 100).rounded())) percent"
        case .cached(let ms):
            return "Already on the display, loaded from its memory in \(Self.spoken(ms)) seconds"
        case .fresh(let ms):
            return "New cover sent in \(Self.spoken(ms)) seconds"
        }
    }

    private static func spoken(_ ms: Int) -> String {
        String(format: "%.1f", Double(ms) / 1000.0)
    }
}

/// One send as the progress line draws it over time. Kept by `NowPlayingScreen` from `sendStage`
/// and the transfer log; `LiveStrip` turns it into fill, colour and fade.
enum StripRun: Equatable {
    /// Nothing in flight: empty track plus the last result's marker.
    case idle
    /// A send is in progress since `start` (cache check, download, dither, BLE).
    case running(start: Date)
    /// The send succeeded at `at`; the fill was at `from`. Animates to full green, then fades.
    case finished(at: Date, from: Double)
    /// The send stopped without a new log entry: skipped, cancelled or failed.
    case ended(at: Date, from: Double)
}

/// Fill timing. While the phone works the fill creeps up on its own with an ease-out curve that
/// approaches `creepCeiling` but never reaches it; real BLE progress fills the rest.
enum StripTiming {
    /// A never-played song found on the card (saved ahead): the line flashes blue / orange, each half this
    /// long, until the board is done, like the keychain's light (firmware `LED_BOTH_FLASH_MS`; 2.9 changes
    /// a second, under the ~3 flashes/s photosensitivity limit).
    static let aheadFlash = 0.17
    // Consumer lights (firmware `ledUpdateConsumer`), seconds.
    static let consumerLoadingPeriod = 1.6
    /// Rainbow loading colour: one hue turn (firmware `LED_LOAD_RAINBOW_MS`).
    static let consumerRainbowLoading = 0.8
    /// Firmware `LED_GREEN_PULSE_MS`: the short green "confirmed" pulse after DRAWN.
    /// Firmware LED_DONE (consumer): green rises in 0.2 s and holds full until 0.7 s, then fades into the
    /// song light over 0.6 s. The app holds green as long, then its glow and words fade over the same 0.6 s.
    static let consumerGreenRise = 0.2
    static let consumerGreenHold = 0.7
    static let consumerBreathPeriod = 2.5
    static let consumerRainbow = 1.0
    static let consumerAmberPeriod = 2.0
    static let consumerAmberOn = 0.7
    static let creepCeiling = 0.6
    static let creepTau = 0.6
    /// Time to run from the current fill to 100% on success (short: the LED snaps to green).
    static let finishFill = 0.06
    /// Green timing matches firmware LED_DONE: full until 220 ms, then a 500 ms fade to off.
    static let hold = 0.22 - finishFill
    static let fade = 0.5
    /// A skipped / cancelled send fades out this fast (the LED just goes off).
    static let endFade = 0.1
    /// When `NowPlayingScreen` drops a finished run back to idle (stops the timeline).
    static var settleAfter: Double { finishFill + hold + fade + 0.15 }

    static func creep(_ elapsed: TimeInterval) -> Double {
        creepCeiling * (1 - exp(-max(0, elapsed) / creepTau))
    }

    static func bleFill(_ progress: Double) -> Double {
        creepCeiling + (1 - creepCeiling) * min(1, max(0, progress))
    }
}

/// The board's status-LED colours (src/main.cpp): blue = cache check / drawing a cached cover,
/// orange = a new cover on its way, green = done, red = error. On the white themes the LED's pure
/// green is darkened to keep 3:1 against the page; the hue stays the LED's.
enum StripColors {
    // What the status LED really looks like (owner, 2026-12-06: "more accurate to the limited led colours").
    // The firmware's values (main.cpp LED_RGB_*, the song / album / loading colours) drive the LED's PWM,
    // which is linear light; a screen reads the same numbers as gamma-encoded sRGB, so a mid value like the
    // 0x50 in LED blue looked much darker and more saturated here than on the box. `led` encodes the LED's
    // light for the screen and shows it at full brightness (the LED's level only dims it, the hue and
    // saturation stay). Near-white on a light page shows as black, where white would vanish.
    static func led(_ hex: UInt32, _ theme: Theme) -> Color {
        let lin = [Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF)].map { $0 / 255 }
        var enc = lin.map { pow($0, 1 / 2.2) }
        let top = enc.max() ?? 0
        guard top > 0 else { return Color(hex: 0x111111) }
        enc = enc.map { $0 / top }
        if theme.colorScheme != .dark, enc.min() ?? 0 > 0.82 { return Color(hex: 0x111111) }
        return Color(red: enc[0], green: enc[1], blue: enc[2])
    }

    static func check(_ theme: Theme) -> Color { led(0x0050FF, theme) }   // LED_RGB_BLUE
    static func fresh(_ theme: Theme) -> Color { led(0xFF5A00, theme) }   // LED_RGB_ORANGE
    static func done(_ theme: Theme) -> Color { led(0x00FF00, theme) }    // LED_RGB_GREEN (pure green since 2026-12-06)
    static func error(_ theme: Theme) -> Color { led(0xFF0000, theme) }   // LED_RGB_RED

    /// Consumer loading colours, as the LED shows them (white is black on a light page).
    static func loading(_ colour: LoadingColour, _ theme: Theme) -> Color {
        switch colour {
        case .none: return .clear  // no loading light (BLE 1.34)
        case .custom, .gradient: return chosen(colour.hex, theme)
        default: return led(colour.hex, theme)
        }
    }

    /// A colour picked in Settings: palette squares are LED values already, a colour-wheel pick is a screen colour
    /// that the board gets gamma-decoded (`LightPalette.ledHex`); either way, show what the LED gives off.
    static func chosen(_ hex: UInt32, _ theme: Theme) -> Color {
        led(LightPalette.ledHex(hex), theme)
    }

    /// White on a white page would vanish: black there (owner, 2026-12-05).
    static func white(_ theme: Theme) -> Color { led(0xFFFFFF, theme) }

    static func amber(_ theme: Theme) -> Color { led(0xFFA000, theme) }
}

struct LiveStrip: View {
    let state: StripState
    var run: StripRun = .idle
    var stage: SendStage = .idle
    /// Highest fill real BLE progress has reached in this send.
    var bleFloor: Double = 0
    /// The fill is exactly `bleFloor` (a GIF's real percentage), with no time-based creep.
    var exactProgress = false
    /// The send that just ended failed: the line turns red and stays.
    var failed = false
    /// What the keychain's LED shows right now (`BLEManager.boardLight`); the line uses the same colour.
    var light: BLEManager.BoardLight = .off
    /// Consumer lights (BLE_PROTOCOL 1.19): the line mirrors the calm LED instead of the per-song colours.
    var style: LightStyle = .developer
    var loadingColour: LoadingColour = .blue
    /// Connection, for the consumer "looking" breathing, amber "lost" blink and connect rainbow.
    var connected = true
    var everConnected = false
    var connectedAt: Date? = nil
    /// When the board started its loading-colour pulse for the current cover (`BLEManager.loadingSince`).
    var loadingSince: Date? = nil
    /// Line width; nil = the theme's (nerd mode passes a thinner one).
    var thickness: CGFloat? = nil
    /// The song's position. One bar, one place (owner, 2026-12-04): it shows how far into the song
    /// you are, and the loading colour takes it over only while a cover is being sent.
    var song: SongClock? = nil
    /// The song part of the bar takes the box's status light colour (owner, 2026-12-05: "show the status
    /// led color as the color of the ... length line"): its colour, or a slow rainbow; nil = the light is
    /// dark, the bar stays ink.
    var songColor: Color? = nil
    var songRainbow = false

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .footnote) private var markerSize: CGFloat = 10

    private enum Marker {
        case none, cached, fresh, failed
    }

    private struct Look {
        var fill: Double
        var color: Color
        var opacity: Double
        /// The unfilled part is dashed during the cache check (a non-colour cue for "checking").
        var dashedTrack: Bool
        var marker: Marker
    }

    var body: some View {
        // Ticks only while something moves; Reduce Motion steps 4x a second with no creep.
        // The song alone only needs a slow tick.
        TimelineView(.animation(minimumInterval: isAnimating || (songRainbow && !reduceMotion) ? (reduceMotion ? 0.25 : nil) : 0.5,
                                paused: !isAnimating && !(song?.playing ?? false))) { context in
            let look = withSong(appearance(at: context.date), at: context.date)
            VStack(spacing: 6) {
                // Only a failure gets a marker (the red x); the cached / fresh dot was removed by request.
                HStack(spacing: 8) {
                    if look.marker == .failed {
                        marker(look.marker)
                            .frame(width: markerSize, height: markerSize)
                    }
                    line(look)
                }
                .frame(height: max(lineWidth + 8, markerSize))
                times(at: context.date)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Display")
        .accessibilityValue(accessibilityText)
    }

    private var lineWidth: CGFloat { thickness ?? theme.stripThickness }

    /// While nothing is loading (the send look is dark or faded out), the line shows the song.
    private func withSong(_ look: Look, at now: Date) -> Look {
        guard let song, look.opacity < 0.05 || look.fill < 0.001, look.marker != .failed else { return look }
        let color: Color
        if songRainbow {
            // Same slow turn as the box's rainbow song light; Reduce Motion holds one hue.
            let turn = reduceMotion ? 0.6 : (now.timeIntervalSince1970 / RainbowSpeed.song.songSeconds).truncatingRemainder(dividingBy: 1)
            color = Color(hue: turn, saturation: 0.85, brightness: 1)
        } else {
            color = songColor ?? theme.ink
        }
        return Look(fill: song.fraction(at: now), color: color, opacity: 0.95, dashedTrack: false, marker: .none)
    }

    /// Elapsed and remaining time. Always takes its height, so nothing below moves when a song starts.
    private func times(at now: Date) -> some View {
        let pos = song?.positionMs(at: now)
        let left = song.map { $0.durationMs - $0.positionMs(at: now) }
        return HStack {
            Text(pos.map(Self.clock) ?? "--:--")
            Spacer()
            Text(left.map { "-" + Self.clock($0) } ?? "--:--")
        }
        .themeText(.footer)
        .monospacedDigit()
        .foregroundStyle(theme.ink)
        .opacity(song == nil ? 0 : 1)
    }

    private static func clock(_ ms: Int) -> String {
        let s = max(0, ms) / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var isAnimating: Bool {
        if style == .consumer {
            if !connected { return true }  // breathing / amber blink
            if let at = connectedAt, Date().timeIntervalSince(at) < StripTiming.consumerRainbow { return true }
        }
        switch run {
        case .idle: return false
        case .running, .finished: return true
        case .ended: return !failed
        }
    }

    private var accessibilityText: String {
        if case .ended = run, failed {
            return "Sending the cover failed"
        }
        return state.accessibilityText
    }

    /// Marker shown when no send is moving: what the last one was.
    private var restingMarker: Marker {
        switch state {
        case .cached: return .cached
        case .fresh: return .fresh
        case .idle, .preparing, .sending: return .none
        }
    }

    private func appearance(at now: Date) -> Look {
        if style == .consumer { return consumerAppearance(at: now) }
        switch run {
        case .idle:
            return Look(fill: 0, color: .clear, opacity: 0, dashedTrack: false, marker: restingMarker)

        case .running(let start):
            let creep: Double
            if exactProgress {
                creep = 0
            } else if reduceMotion {
                creep = stage == .checking ? StripTiming.creepCeiling / 2 : StripTiming.creepCeiling
            } else {
                creep = StripTiming.creep(now.timeIntervalSince(start))
            }
            let checking = stage == .checking
            // Same colour as the keychain's LED at this moment; while the board has not answered yet
            // (LED dark) only the dashed track shows.
            let color = lineColor(now: now)
            return Look(
                fill: min(1, max(creep, bleFloor)),
                color: color ?? .clear,
                opacity: color == nil ? 0 : 1,
                dashedTrack: checking,
                marker: .none
            )

        case .finished(let at, let from):
            let dt = now.timeIntervalSince(at)
            let fill: Double
            if reduceMotion {
                fill = 1
            } else {
                let k = min(1, max(0, dt / StripTiming.finishFill))
                fill = from + (1 - from) * (1 - pow(1 - k, 3))
            }
            let fadeStart = StripTiming.finishFill + StripTiming.hold
            let opacity: Double
            if dt <= fadeStart {
                opacity = 1
            } else if reduceMotion {
                opacity = 0
            } else {
                opacity = max(0, 1 - (dt - fadeStart) / StripTiming.fade)
            }
            return Look(fill: fill, color: StripColors.done(theme), opacity: opacity, dashedTrack: false, marker: restingMarker)

        case .ended(let at, let from):
            if failed {
                return Look(fill: 1, color: StripColors.error(theme), opacity: 1, dashedTrack: false, marker: .failed)
            }
            let dt = now.timeIntervalSince(at)
            let opacity = reduceMotion ? 0 : max(0, 1 - dt / StripTiming.endFade)
            return Look(fill: from, color: StripColors.fresh(theme), opacity: opacity, dashedTrack: false, marker: .none)
        }
    }

    /// 0...1 on a cosine: 0 at the start of each period, 1 half-way (firmware `ledWave`).
    private func wave(_ t: TimeInterval, period: TimeInterval) -> Double {
        let x = (max(0, t).truncatingRemainder(dividingBy: period)) / period
        return (1 - cos(x * 2 * .pi)) / 2
    }

    /// The loading colour at `elapsed` seconds into the pulse: Rainbow turns through the hues like the LED
    /// (firmware `LED_LOAD_RAINBOW_MS`); Reduce Motion keeps Rainbow on one hue.
    private func loadingColor(_ elapsed: TimeInterval) -> Color {
        guard loadingColour == .rainbow else { return StripColors.loading(loadingColour, theme) }
        let turn = reduceMotion ? 0.6 : (max(0, elapsed) / RainbowSpeed.loading.loadingSeconds).truncatingRemainder(dividingBy: 1)
        return Color(hue: turn, saturation: 1, brightness: 1)
    }

    /// The consumer LED, brightness as opacity (firmware `ledUpdateConsumer`); while a cover loads the
    /// line also fills with its progress.
    private func consumerAppearance(at now: Date) -> Look {
        func lit(_ color: Color, _ level: Double, fill: Double = 1, dashed: Bool = false) -> Look {
            Look(fill: fill, color: color, opacity: max(0, min(1, level)), dashedTrack: dashed, marker: .none)
        }
        let dark = Look(fill: 0, color: .clear, opacity: 0, dashedTrack: false, marker: .none)
        let epoch = now.timeIntervalSince1970
        if !connected {
            if everConnected {
                // Slow amber blink (Reduce Motion: steady amber).
                let on = reduceMotion || epoch.truncatingRemainder(dividingBy: StripTiming.consumerAmberPeriod) < StripTiming.consumerAmberOn
                return on ? lit(StripColors.amber(theme), 0.8) : dark
            }
            let level = reduceMotion ? 0.5 : 0.06 + 0.8 * wave(epoch, period: StripTiming.consumerBreathPeriod)
            return lit(StripColors.white(theme), level)
        }
        switch run {
        case .running(let start):
            // "A cover is coming": loading-colour pulse from the miss reply (or a hit's TRANSITION_START,
            // `loadingSince`) until DRAWN; dark before the board has said (owner, 2026-11-23).
            guard let since = loadingSince, since >= start else { return dark }
            let elapsed = now.timeIntervalSince(since)
            let level = reduceMotion ? 0.8 : 1 - 0.75 * wave(elapsed, period: StripTiming.consumerLoadingPeriod)
            // The line loads while it pulses (owner, 2026-11-23): the same creep + real BLE progress as
            // developer lights; the green pulse then shows it full.
            let creep = exactProgress ? 0
                : (reduceMotion ? StripTiming.creepCeiling : StripTiming.creep(now.timeIntervalSince(start)))
            return lit(loadingColor(elapsed), level, fill: min(1, max(creep, bleFloor)), dashed: stage == .checking)
        case .finished(let at, _):
            // Fully drawn (DRAWN): one short green "confirmed" pulse, like the LED.
            let dt = now.timeIntervalSince(at)
            guard dt < StripTiming.consumerGreenHold else { return dark }
            let rise = min(1, dt / StripTiming.consumerGreenRise)
            return lit(StripColors.done(theme), reduceMotion ? 1 : sin(rise * .pi / 2))
        case .ended(let at, let from):
            if failed {
                return Look(fill: 1, color: StripColors.error(theme), opacity: 1, dashedTrack: false, marker: .failed)
            }
            let dt = now.timeIntervalSince(at)
            return lit(StripColors.loading(loadingColour, theme), reduceMotion ? 0 : max(0, 0.5 - dt / StripTiming.endFade),
                       fill: from)
        case .idle:
            if let at = connectedAt {
                let dt = now.timeIntervalSince(at)
                if dt >= 0 && dt < StripTiming.consumerRainbow {
                    // One rainbow sweep (Reduce Motion: skipped).
                    return reduceMotion ? dark : lit(Color(hue: dt / StripTiming.consumerRainbow, saturation: 1, brightness: 1), 1)
                }
            }
            return dark
        }
    }

    /// nil = the keychain's LED is dark right now.
    private func lineColor(now: Date) -> Color? {
        switch light {
        case .off: return nil
        case .cache: return StripColors.check(theme)
        case .new: return StripColors.fresh(theme)
        case .ahead(let since):
            // Same 150 ms halves as firmware LED_BOTH, starting blue. Reduce Motion: steady blue.
            if reduceMotion { return StripColors.check(theme) }
            let half = Int(max(0, now.timeIntervalSince(since)) / StripTiming.aheadFlash)
            return half % 2 == 0 ? StripColors.check(theme) : StripColors.fresh(theme)
        }
    }

    @ViewBuilder
    private func marker(_ marker: Marker) -> some View {
        switch marker {
        case .cached:
            StateMarker(filled: true, fillColor: StripColors.check(theme), ringColor: StripColors.check(theme), size: markerSize)
        case .fresh:
            StateMarker(filled: false, fillColor: StripColors.fresh(theme), ringColor: StripColors.fresh(theme), size: markerSize)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: markerSize, weight: .bold))
                .foregroundStyle(StripColors.error(theme))
        case .none:
            Color.clear
        }
    }

    private func line(_ look: Look) -> some View {
        let width = lineWidth
        let shape = WobbleLine(
            amplitude: theme.wobble * 1.2,
            bow: theme.isWobbly ? 2.5 : 0,
            seed: 21,
            inset: width / 2
        )
        // The dashed track is drawn in a colour with at least 3:1 contrast, since the dashes carry
        // meaning; the plain empty track is decorative.
        let trackDash: [CGFloat] = look.dashedTrack ? [width * 1.2, width * 1.8] : []
        let trackColor = look.dashedTrack ? theme.ringOff : theme.rule
        let showsFill = look.fill > 0.001 && look.opacity > 0.001
        return ZStack {
            ThemedStroke(shape: shape, color: trackColor, lineWidth: width, dash: trackDash)
            if showsFill {
                ThemedStroke(shape: shape.trim(from: 0, to: CGFloat(look.fill)), color: look.color, lineWidth: width)
                    .opacity(look.opacity)
            }
        }
    }
}

// MARK: - Track info

struct TrackInfo: View {
    let title: String
    let subtitle: String?
    /// Nerd mode: tighter (the text itself is scaled down by `themeTextScale`).
    var compact = false
    /// Nerd mode's player row: left-aligned next to the cover; the title may take two lines.
    var leading = false
    @Environment(\.theme) private var theme

    var body: some View {
        // A new song's words arrive in the theme's own motion (pop / blur / roll).
        ThemedChange(key: title + "\u{1F}" + (subtitle ?? "")) {
            words
        }
        .accessibilityElement(children: .combine)
    }

    private var words: some View {
        let textAlign: TextAlignment = leading ? .leading : .center
        let frameAlign: Alignment = leading ? .leading : .center
        let column = VStack(alignment: leading ? .leading : .center, spacing: compact ? 2 : 5) {
            Text(title)
                .themeText(.trackTitle)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(textAlign)
                // Normal screen (owner, 2026-12-05): up to two lines, then smaller until the whole name
                // fits; nothing is cut. Compact (nerd mode) keeps one line so the details sit higher.
                .lineLimit(compact ? 1 : 2)
                .minimumScaleFactor(compact ? 1 : 0.5)
                .frame(maxWidth: .infinity, alignment: frameAlign)
            if let subtitle {
                Text(subtitle)
                    .themeText(.trackArtist)
                    .foregroundStyle(theme.inkSoft)
                    .multilineTextAlignment(textAlign)
                    .lineLimit(1)
                    .minimumScaleFactor(compact ? 1 : 0.6)
                    .frame(maxWidth: .infinity, alignment: frameAlign)
            }
        }
        return Group {
            if compact {
                column
            } else {
                // Always as tall as a two-line title and one artist line, so a short or long name never
                // moves the bar and the controls under it (owner, 2026-12-05).
                ZStack(alignment: leading ? .topLeading : .top) {
                    VStack(spacing: 5) {
                        Text("A\nA").themeText(.trackTitle).lineLimit(2)
                        Text("A").themeText(.trackArtist).lineLimit(1)
                    }
                    .hidden()
                    .accessibilityHidden(true)
                    column
                }
            }
        }
    }
}

// MARK: - Playback controls

struct PlaybackControls: View {
    @ObservedObject var spotifyManager: SpotifyManager
    /// Nerd mode: smaller glyphs, every button still a 44pt target.
    var compact = false
    /// A photo or GIF is on the box: play/pause shows a photo and takes the box back to the music.
    var photoUp = false
    var onPhoto: () -> Void = {}
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .title3) private var skipSize: CGFloat = 22
    @ScaledMetric(relativeTo: .title) private var playSize: CGFloat = 30
    @Environment(\.uiScale) private var k

    var body: some View {
        let skip = (compact ? skipSize * 0.7 : skipSize) * k
        let play = (compact ? playSize * 0.62 : playSize) * k
        // Compact sits beside the nerd-mode cover, so its 44 pt buttons nearly touch.
        HStack(spacing: compact ? 4 : 34 * k) {
            control(.previous, size: skip, minFrame: compact ? 40 : 44 * k, color: theme.control, label: "Previous track") {
                Task { await spotifyManager.skipToPrevious() }
            }
            mainButton(size: play, minFrame: compact ? 40 : 56 * k)
            control(.next, size: skip, minFrame: compact ? 40 : 44 * k, color: theme.control, label: "Next track") {
                Task { await spotifyManager.skipToNext() }
            }
        }
    }

    /// One square for play / pause and the photo: while a photo or GIF is up it shows a photo and takes the box
    /// back to the music; then the same square turns into play or pause (owner, 2026-12-06), with the theme's
    /// swap motion, instead of one button replacing another.
    private func mainButton(size: CGFloat, minFrame: CGFloat) -> some View {
        let playing = spotifyManager.isPlaying
        return Button {
            if photoUp { onPhoto(); return }
            // Flips at once; rapid taps send only the latest (`SpotifyManager.setPlaying`).
            let play = !playing
            Task {
                // Nothing to resume, or Spotify isn't open anywhere (404): open it.
                if play, spotifyManager.currentTrack == nil {
                    await MainActor.run { SpotifyApp.open() }
                } else if !(await spotifyManager.setPlaying(play)), play {
                    await MainActor.run { SpotifyApp.open() }
                }
            }
        } label: {
            // The photo's lines move into the play / pause shape (and back), not a swap of two icons.
            MorphGlyph(state: photoUp ? .photo : (playing ? .pause : .play), color: theme.onPrimary,
                       size: size * 0.8)
            .frame(width: max(minFrame, size + 16), height: max(minFrame, size + 16))
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(photoUp ? "Photo on your box" : (playing ? "Pause" : "Play"))
        .accessibilityHint(photoUp ? "Shows the song that is playing on your box again" : "")
    }

    private func control(
        _ glyph: Glyph,
        size: CGFloat,
        minFrame: CGFloat,
        color: Color,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // Play <-> pause swaps in the theme's motion too. Play/pause sits on a filled square
            // (Figma: white on night, black on day); skips stay bare.
            let main = glyph == .play || glyph == .pause
            ThemedChange(key: "\(glyph.rawValue)") {
                GlyphIcon(glyph: glyph, color: main ? theme.onPrimary : color, size: main ? size * 0.8 : size)
            }
            .frame(width: max(minFrame, size + 16), height: max(minFrame, size + 16))
            .background(
                RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                    .fill(main ? theme.primaryFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(label)
    }
}

// MARK: - Footer

struct NowPlayingFooter: View {
    let primary: String
    let secondary: String?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 4) {
            Text(primary)
                .themeText(.footer)
                .foregroundStyle(theme.headerLink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(minHeight: 24)
            if let secondary {
                Text(secondary)
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Dim light on the left and right of the cover only (the box shows its light on its sides).
struct SideGlow: View {
    let color: Color?
    /// The box's slow rainbow: one colour wheel every 8 s, like the board.
    var rainbow = false
    /// The box is searching: its light flashes on and off every 0.5 s, so the glow does too.
    var flashes = false
    let side: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The last real colour, so the glow fades out in it (not to clear) when the light goes dark or Live
    /// opens.
    @State private var lastColor: Color = .clear

    /// The glow is drawn and blurred once at this size and scaled to `side` (owner, 2026-12-05: the Live
    /// switch "looks a little choppy"): a scale is a cheap transform, while a blur re-drawn at every step
    /// of the resize was not.
    private static let drawSide: CGFloat = 300

    var body: some View {
        let fill = color ?? lastColor
        Group {
            if rainbow {
                TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 1.0 / 20)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    bars(Color(hue: (t / RainbowSpeed.song.songSeconds).truncatingRemainder(dividingBy: 1), saturation: 1, brightness: 1))
                }
            } else if flashes && !reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let on = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                    bars(fill.opacity(on ? 1 : 0))
                }
            } else {
                bars(fill)
            }
        }
        .frame(width: Self.drawSide * 0.95, height: Self.drawSide * 1.1)
        .blur(radius: Self.drawSide * 0.09)
        // Along the whole left and right sides, top to bottom, never above or below the box (owner,
        // 2026-12-06): the bars run past the case and the blur is cut to the case's own height, with only a
        // short fade at its very top and bottom. Wide enough that the sides spread freely.
        .frame(width: Self.drawSide * 1.6, height: Self.drawSide)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .black, location: 0.05),
                                     .init(color: .black, location: 0.95),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        // No drawingGroup here: it clipped the blur to the bars' frame and the glow all but vanished.
        .scaleEffect(side / Self.drawSide)
        .frame(width: side * 1.6, height: side)
        // A little stronger than before (owner, 2026-12-05: was 0.35 / 0.22), as in Figma.
        .opacity(color == nil && !rainbow ? 0 : (theme.colorScheme == .dark ? 0.45 : 0.28))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: color == nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: color)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: rainbow)
        .onAppear { if let color { lastColor = color } }
        .onChange(of: color) { new in if let new { lastColor = new } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bars(_ c: Color) -> some View {
        HStack(spacing: Self.drawSide * 0.7) {
            Rectangle().fill(c)
            Rectangle().fill(c)
        }
    }
}
