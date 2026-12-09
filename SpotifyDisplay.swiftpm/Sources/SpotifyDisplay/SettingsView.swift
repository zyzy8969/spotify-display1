import SwiftUI
import UIKit

/// "Your box" (the Box tab, Figma frame 05): what the box is showing and how many covers it keeps, then
/// square panels: SCREEN (brightness, transition, speed, start-up picture), LIGHT (status light and
/// loading colour, one page), APP (day/night, Spotify, live mode, advanced) and STORAGE (stats, the
/// covers saved on the box, clearing them). Sub-pages are pushed on a NavigationStack (`BoxRoute`,
/// BoxPages.swift). Still opens as a sheet from older entry points (then its header closes it).
struct SettingsView: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var spotifyManager: SpotifyManager
    @ObservedObject var bleManager: BLEManager

    @Environment(\.dismiss) private var sheetDismiss
    @Environment(\.tabPage) private var tabPage
    @Environment(\.coverFlight) private var coverFlight
    /// Back to Now when shown as a tab; otherwise closes the sheet.
    private func dismiss() { if let tabPage { tabPage() } else { sheetDismiss() } }
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true
    /// Switched-off transitions, for the Transition row's value.
    @AppStorage(TransitionPrefs.storageKey) private var disabledTransitionsRaw = ""
    @AppStorage(TransitionSpeeds.storageKey) private var speedsRaw = ""
    @AppStorage(TransitionSpeeds.randomKey) private var randomSpeed = TransitionSpeeds.randomDefault
    /// Live (nerd) mode is available: Now Playing shows its live-mode button.
    @AppStorage(NerdMode.enabledKey) private var nerdEnabled = false
    /// Live layout currently on; switched off with the feature.
    @AppStorage(NerdMode.layoutKey) private var nerdLayout = false
    /// Show a random starred photo when the box connects with nothing playing.
    @AppStorage(PhotoLibrary.startupPictureKey) private var startupPicture = false
    @ObservedObject private var shownCovers = ShownCovers.shared

    @State private var path: [BoxRoute] = []
    @State private var showTransitions = false
    @State private var showBrightness = false
    @State private var brightnessValue: Double = 200
    @State private var confirmClear = false
    @State private var confirmForget = false
    @State private var confirmReset = false
    @State private var confirmClearSaved = false
    /// Each page grows out of the row (or the box card) that opened it (iOS 18 zoom; a push before that).
    @Namespace private var zoomNS

    var body: some View {
        NavigationStack(path: $path) {
            mainPage
                .toolbar(.hidden, for: .navigationBar)
                // On its first page (nothing pushed), so swiping from the edge may close Settings itself.
                .preference(key: SettingsAtRootKey.self, value: path.isEmpty)
                .navigationDestination(for: BoxRoute.self) { route in
                    destination(route)
                        .environment(\.theme, theme)
                        // Song details shows the box's real cover and its transitions (owner, 2026-12-09).
                        .environment(\.coverFlight, coverFlight)
                        .toolbar(.hidden, for: .navigationBar)
                        .zoomDestination(route, in: zoomNS)
                }
        }
        .sheet(isPresented: $showTransitions) {
            TransitionPickerView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        .sheet(isPresented: $confirmClear) {
            ClearCoversSheet(count: bleManager.sdCacheEntryCount) {
                Task {
                    try? await bleManager.clearDisplayCache()
                    ShownCovers.shared.removeAll()
                }
            }
            .environment(\.theme, theme)
            .preferredColorScheme(theme.colorScheme)
        }
    }

    @ViewBuilder
    private func destination(_ route: BoxRoute) -> some View {
        switch route {
        case .statusLight: StatusLightPage(bleManager: bleManager)
        case .songDetails: SongDetailsPage(bleManager: bleManager)
        case .spotify: SpotifyAccountPage(spotifyManager: spotifyManager)
        case .advanced: AdvancedPage(spotifyManager: spotifyManager)
        case .saved: SavedOnBoxPage(bleManager: bleManager)
        case .stats: LifetimeStatsView(bleManager: bleManager, spotifyManager: spotifyManager)
        case .help: HelpPage(bleManager: bleManager, spotifyManager: spotifyManager)
        }
    }

    private var mainPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SheetHeader(title: theme.id.text(.settings)) { dismiss() }
                // Large screens: the sections side by side, so the page fits without scrolling.
                PageColumns(minColumn: 300 * ui) {
                boxCard
                    .padding(.top, 4)

                BoxSection(label: "Screen", top: 16) {
                    StatsPanel {
                        BoxButtonRow(row: BoxRow(title: "Brightness", value: "\(brightnessPercent)%")) {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { showBrightness.toggle() }
                        }
                        .accessibilityHint(showBrightness ? "Hides the slider" : "Shows a slider")
                        if showBrightness {
                            brightnessSlider
                                .transition(.opacity)
                        }
                        StatsPanelRule()
                        // One row (owner, 2026-12-04): which ones and their speed are both set inside.
                        BoxButtonRow(row: BoxRow(title: "Transitions", value: transitionsValue)) { showTransitions = true }
                        StatsPanelRule()
                        // The status light and loading colour are one page.
                        BoxButtonRow(row: BoxRow(title: "Light", value: statusLightValue)) { path.append(.statusLight) }
                            .zoomSource(BoxRoute.statusLight, in: zoomNS)
                        StatsPanelRule()
                        toggleRow("Start-up picture", isOn: $startupPicture)
                        StatsPanelRule()
                        // The flash option lives inside this page now (BLE 1.37): one place for the song words.
                        BoxButtonRow(row: BoxRow(title: "Song details", value: songDetailsValue)) { path.append(.songDetails) }
                            .zoomSource(BoxRoute.songDetails, in: zoomNS)
                    }
                    // Inside the section, so columns never split it from its rows.
                    BoxFootnote(text: "Start-up picture: when your box connects and nothing is playing, it shows one of your starred photos or GIFs (Library: touch and hold one to star it). Song details: when the title and artist show over the cover, and how they look.")
                }

                BoxSection(label: "App", top: 16) {
                    StatsPanel {
                        HStack {
                            Text("Appearance")
                                .themeText(.row)
                                .foregroundStyle(theme.ink)
                            Spacer(minLength: 8)
                            DayNightPicker(dark: $boxDark)
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 10)
                        .frame(minHeight: 54 * ui)
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Spotify",
                                                 value: spotifyManager.isAuthenticated ? "Signed in" : "Signed out")) {
                            path.append(.spotify)
                        }
                        .zoomSource(BoxRoute.spotify, in: zoomNS)
                        StatsPanelRule()
                        toggleRow("Live mode", isOn: $nerdEnabled)
                            .onChange(of: nerdEnabled) { on in
                                if !on { nerdLayout = false }
                            }
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Help")) { path.append(.help) }
                            .zoomSource(BoxRoute.help, in: zoomNS)
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Advanced")) { path.append(.advanced) }
                            .zoomSource(BoxRoute.advanced, in: zoomNS)
                    }
                }

                yourBoxSection

                BoxSection(label: "Storage", top: 16) {
                    StatsPanel {
                        BoxButtonRow(row: BoxRow(title: "Stats")) { path.append(.stats) }
                            .zoomSource(BoxRoute.stats, in: zoomNS)
                        StatsPanelRule()
                        // Saved grows out of the box card above (its source), not this row.
                        BoxButtonRow(row: BoxRow(title: "Saved on your box", value: savedValue)) { path.append(.saved) }
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Clear saved covers", trailing: .none,
                                                 titleColor: bleManager.isConnected ? theme.destructive : theme.inkFaint)) {
                            confirmClear = true
                        }
                        .disabled(!bleManager.isConnected)
                        .accessibilityHint(bleManager.isConnected ? "Asks first" : "Connect your box first")
                    }
                }

                BoxSection(label: "Reset", top: 16) {
                    StatsPanel {
                        BoxButtonRow(row: BoxRow(title: "Clear saved memory", trailing: .none, titleColor: theme.destructive)) {
                            confirmClearSaved = true
                        }
                        .accessibilityHint("Asks first")
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Reset the app", trailing: .none, titleColor: theme.destructive)) {
                            confirmReset = true
                        }
                        .accessibilityHint("Asks first")
                    }
                }
                .alert("Clear saved memory?", isPresented: $confirmClearSaved) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear", role: .destructive) { AppReset.clearSaved() }
                } message: {
                    Text("This deletes the photos, GIFs and cover history saved on this phone, then closes the app. Your settings, Spotify sign-in and your box stay as they are.")
                }
                .alert("Reset the app?", isPresented: $confirmReset) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive) { AppReset.wipe(spotifyManager: spotifyManager) }
                } message: {
                    Text("This signs you out of Spotify and deletes the photos, GIFs and settings on this phone, then closes the app. Open it again to set up from the start. Your box keeps its saved covers.")
                }
                }
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .bouncesOnlyWhenNeeded()
        .background(theme.background.ignoresSafeArea())
        .onAppear {
            brightnessValue = Double(bleManager.brightness)
        }
    }

    // MARK: Pieces

    /// Firmware update and the pairing lock (BLE_PROTOCOL 1.39).
    private var yourBoxSection: some View {
        BoxSection(label: "Your box", top: 16) {
            StatsPanel {
                if let progress = bleManager.firmwareProgress {
                    BoxRow(title: "Updating your box", value: "\(Int(progress * 100))%", trailing: .none)
                    ProgressView(value: progress)
                        .tint(theme.sliderTint)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                } else if bleManager.firmwareUpdateAvailable {
                    BoxButtonRow(row: BoxRow(title: "Update your box", value: "New version")) {
                        Task { await bleManager.updateFirmware() }
                    }
                } else {
                    BoxRow(title: "Box software",
                           value: bleManager.boardFirmwareBuild == nil ? "Not connected" : "Up to date", trailing: .none)
                }
                StatsPanelRule()
                if bleManager.boxForgotten {
                    BoxButtonRow(row: BoxRow(title: "Pair a box")) { bleManager.connectAfterForget() }
                } else {
                    BoxButtonRow(row: BoxRow(title: "Forget this box", trailing: .none,
                                             titleColor: bleManager.isConnected ? theme.destructive : theme.inkFaint)) {
                        confirmForget = true
                    }
                    .disabled(!bleManager.isConnected || bleManager.firmwareProgress != nil)
                }
            }
            BoxFootnote(text: yourBoxFootnote)
        }
        .alert("Forget this box?", isPresented: $confirmForget) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { bleManager.forgetBox() }
        } message: {
            Text("Any phone can then pair with it using the code on its screen. Also forget Spotify Display in iPhone Settings > Bluetooth.")
        }
    }

    private var yourBoxFootnote: String {
        if let problem = bleManager.pairingProblem { return problem }
        if let error = bleManager.firmwareError { return error }
        if bleManager.boxForgotten { return "Forgotten. In iPhone Settings > Bluetooth, forget Spotify Display too, then tap Pair a box." }
        if bleManager.firmwareProgress != nil { return "Keep the app open and your box plugged in. This can take a few minutes." }
        return "Only this phone can use your box."
    }

    /// Figma: the cover the box is showing, "Connected" (or looking) and how many covers it keeps, with the song
    /// and small playback controls beside the box (owner, 2026-12-09: "move the music ui right next to where it says
    /// the box, small and on top middle"), so songs can be skipped while changing settings.
    /// Tapping the top part opens Saved on your box.
    private var boxCard: some View {
        VStack(spacing: 0) {
            Button { path.append(.saved) } label: {
                HStack(spacing: 14) {
                    cardBox
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(bleManager.isConnected ? theme.spotify : theme.display)
                                .frame(width: 6 * ui, height: 6 * ui)
                            Text(cardStatus)
                                .themeText(.eyebrow)
                                .monospacedDigit()
                                .foregroundStyle(theme.inkFaint)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        Text(cardSongTitle)
                            .themeText(.row)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if let artist = cardSongArtist {
                            Text(artist)
                                .themeText(.footnote)
                                .foregroundStyle(theme.inkSoft)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, spotifyManager.isAuthenticated ? 6 : 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
            .zoomSource(BoxRoute.saved, in: zoomNS)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens what is saved on your box")
            .accessibilityAction(named: "Flip the box") { flipBox() }
            if spotifyManager.isAuthenticated {
                PlaybackControls(spotifyManager: spotifyManager, compact: true, photoUp: bleManager.photoHold,
                                 onPhoto: { flipBox() })
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    private var cardStatus: String {
        guard bleManager.isConnected else { return theme.id.text(.lookingForDisplay).uppercased() }
        let detail = cardDetail
        return detail == "CONNECTED" ? detail : "CONNECTED \u{00B7} " + detail
    }

    private var cardSongTitle: String {
        spotifyManager.currentTrack?.name ?? (bleManager.isConnected ? "Nothing playing" : "Keep it close and on")
    }

    private var cardSongArtist: String? {
        guard let t = spotifyManager.currentTrack else { return nil }
        return t.artists.map(\.name).joined(separator: ", ")
    }

    private var cardFront: UIImage? {
        coverFlight?.front ?? bleManager.currentAlbumArt.flatMap { UIImage(data: $0) }
    }

    /// The same box as on Now, small: case, cover and the picture tucked behind (owner, 2026-12-06: they move
    /// as one, and the box can be flipped here too). Tap it to flip; tap the rest of the card for Saved.
    @ViewBuilder
    private var cardBox: some View {
        Group {
            if let housing = theme.housing {
                BoxUnit(housing: housing, side: 64, linked: bleManager.isConnected, front: cardFront, back: nil,
                        glow: coverFlight?.glow, glowRainbow: coverFlight?.glowRainbow ?? false, mirrors: true,
                        animation: coverFlight?.animation, animationLoop: coverFlight?.animationLoop ?? 0,
                        animationLoopSeconds: coverFlight?.animationLoopSeconds)
            } else {
                MirrorScreen(front: cardFront, animation: coverFlight?.animation,
                             animationLoop: coverFlight?.animationLoop ?? 0,
                             animationLoopSeconds: coverFlight?.animationLoopSeconds)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
        }
        // The player's box flies in here when Settings opens (and back out when it closes).
        .coverFrameSource(card: true)
        .opacity(coverFlight?.flying == true ? 0 : 1)
        // Spins with the player's box when the board starts the swap's transition (`CoverFlight.turns`).
        .rotation3DEffect(.degrees(coverFlight?.turns ?? 0), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .frame(width: 64 * ui)
        .contentShape(Rectangle())
        .highPriorityGesture(TapGesture().onEnded { flipBox() })
        .accessibilityHidden(true)
    }

    private func flipBox() {
        coverFlight?.onFlip?()
    }

    private var cardDetail: String {
        guard bleManager.isConnected else { return "KEEP IT CLOSE AND SWITCHED ON" }
        if let count = bleManager.sdCacheEntryCount { return "\(count.formatted()) SAVED" }
        return bleManager.sdCacheCountLoading ? "COUNTING\u{2026}" : "CONNECTED"
    }

    private var brightnessSlider: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.min").foregroundStyle(theme.inkSoft).accessibilityHidden(true)
            Slider(value: $brightnessValue, in: 0...255, step: 1) {
                Text("Screen brightness")
            }
            .tint(theme.sliderTint)
            .accessibilityValue("\(brightnessPercent) percent")
            .onChange(of: brightnessValue) { newValue in
                bleManager.setBrightness(UInt8(min(255, max(0, newValue))))
            }
            Image(systemName: "sun.max.fill").foregroundStyle(theme.inkSoft).accessibilityHidden(true)
        }
        .font(.system(size: 14 * ui, weight: .medium))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var brightnessPercent: Int { Int((brightnessValue / 255 * 100).rounded()) }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .themeText(.row)
                .foregroundStyle(theme.ink)
        }
        .toggleStyle(ThemedToggleStyle())
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(minHeight: 54 * ui)
    }

    // MARK: Values

    /// "42 on · Normal": how many are switched on (or the only one's name) and the speed.
    private var transitionsValue: String {
        let off = TransitionPrefs.disabledSet(from: disabledTransitionsRaw)
        let on = TransitionCatalog.all.filter { !off.contains($0.id) }
        let which = on.count == 1 ? on[0].name : on.isEmpty ? "None" : "\(on.count) on"
        return which + " \u{00B7} " + speedValue
    }

    private var speedValue: String {
        TransitionSpeeds.mode(speedsRaw: speedsRaw, random: randomSpeed)?.title ?? "Custom"
    }

    /// "Start · 5 s", "Both · 8 s", "Always" (Aa) or "Off".
    private var songDetailsValue: String {
        if bleManager.songTextOn { return "Always" }
        guard bleManager.songTextFlashOn else { return "Off" }
        return "\(bleManager.songTextWhen.title) \u{00B7} \(bleManager.songTextFlashSeconds) s"
    }

    private var statusLightValue: String {
        if bleManager.statusLedLevel == 0 { return "Off" }
        switch bleManager.songLight {
        case .album: return "Album colour"
        case .colour: return "One colour"
        case .rainbow: return "Rainbow"
        case .fade: return "Fade"
        case .off: return "Off in songs"
        }
    }

    private var loadingValue: String {
        switch bleManager.loadingColour {
        case .gradient: return "Fade"
        case .rainbow: return "Rainbow"
        case .none: return "None"
        default: return "One colour"
        }
    }

    private var savedValue: String? {
        let n = shownCovers.entries.count
        return n > 0 ? n.formatted() : nil
    }
}

// MARK: - Day / night

/// Day or night, as a small square segmented switch (Figma "Appearance"). The switch fades the whole
/// app (`ThemeFade`).
struct DayNightPicker: View {
    @Environment(\.uiScale) private var ui
    @Binding var dark: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            segment("Day", icon: "sun.max", isNight: false)
            segment("Night", icon: "moon", isNight: true)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.rule))
    }

    private func segment(_ title: String, icon: String, isNight: Bool) -> some View {
        let selected = dark == isNight
        return Button {
            guard !selected else { return }
            ThemeFade.perform { dark = isNight }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11 * ui, weight: .medium))
                Text(title).themeText(.footnote)
            }
            .foregroundStyle(selected ? theme.ink : theme.inkSoft)
            .padding(.horizontal, 10)
            .frame(minHeight: 32 * ui)
            .background(RoundedRectangle(cornerRadius: 2).fill(selected ? theme.background : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Toggle

/// A themed switch: filled track = on, outlined track = off (shape, not just colour), knob
/// position as a third cue. VoiceOver sees a standard switch via `accessibilityRepresentation`.
struct ThemedToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemedToggleBody(configuration: configuration)
    }
}

struct ThemedToggleBody: View {
    @Environment(\.uiScale) private var ui
    let configuration: ToggleStyleConfiguration
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if reduceMotion {
                configuration.isOn.toggle()
            } else {
                withAnimation(.easeOut(duration: 0.15)) {
                    configuration.isOn.toggle()
                }
            }
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 12)
                track
            }
            .frame(minHeight: 44 * ui)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
        }
    }

    private var track: some View {
        let isOn = configuration.isOn
        // The box: a square switch, green when on, a square knob that slides.
        let shape = RoundedRectangle(cornerRadius: 3)
        return ZStack(alignment: isOn ? .trailing : .leading) {
            if isOn {
                shape.fill(theme.toggleOnFill)
            } else {
                shape.stroke(theme.toggleOff, lineWidth: 2)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(isOn ? theme.toggleOnKnob : theme.toggleOff)
                .frame(width: 20 * ui, height: 20 * ui)
                .padding(5)
        }
        .frame(width: 50 * ui, height: 30 * ui)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isOn)
    }
}

/// Settings is showing its first page (no sub-page pushed): Now's edge swipe may close it then, and only then.
struct SettingsAtRootKey: PreferenceKey {
    static var defaultValue = true
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value && nextValue() }
}
