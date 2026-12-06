import SwiftUI
import UIKit

/// "Your box" (the Box tab, Figma frame 05): what the box is showing and how many covers it keeps, then
/// square panels: SCREEN (brightness, transition, speed, start-up picture), LIGHT (status light and
/// loading colour, one page), APP (day/night, Spotify, live mode, advanced) and STORAGE (stats, the
/// covers saved on the box, clearing them). Sub-pages are pushed on a NavigationStack (`BoxRoute`,
/// BoxPages.swift). Still opens as a sheet from older entry points (then its header closes it).
struct SettingsView: View {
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

    var body: some View {
        NavigationStack(path: $path) {
            mainPage
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: BoxRoute.self) { route in
                    destination(route)
                        .environment(\.theme, theme)
                        .toolbar(.hidden, for: .navigationBar)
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
        case .spotify: SpotifyAccountPage(spotifyManager: spotifyManager)
        case .advanced: AdvancedPage(spotifyManager: spotifyManager)
        case .saved: SavedOnBoxPage(bleManager: bleManager)
        case .stats: LifetimeStatsView(bleManager: bleManager, spotifyManager: spotifyManager)
        }
    }

    private var mainPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SheetHeader(title: theme.id.text(.settings)) { dismiss() }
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
                        StatsPanelRule()
                        toggleRow("Start-up picture", isOn: $startupPicture)
                    }
                }
                BoxFootnote(text: "Start-up picture: when your box connects and nothing is playing, it shows one of your starred photos or GIFs (Library: touch and hold one to star it).")
                    .padding(.top, 8)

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
                        .frame(minHeight: 54)
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Spotify",
                                                 value: spotifyManager.isAuthenticated ? "Signed in" : "Signed out")) {
                            path.append(.spotify)
                        }
                        StatsPanelRule()
                        toggleRow("Live mode", isOn: $nerdEnabled)
                            .onChange(of: nerdEnabled) { on in
                                if !on { nerdLayout = false }
                            }
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Advanced")) { path.append(.advanced) }
                    }
                }

                BoxSection(label: "Storage", top: 16) {
                    StatsPanel {
                        BoxButtonRow(row: BoxRow(title: "Stats")) { path.append(.stats) }
                        StatsPanelRule()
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
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .background(theme.background.ignoresSafeArea())
        .onAppear {
            brightnessValue = Double(bleManager.brightness)
        }
    }

    // MARK: Pieces

    /// Figma: the cover the box is showing, "Connected" (or looking) and how many covers it keeps.
    /// Tapping it opens Saved on your box.
    private var boxCard: some View {
        Button { path.append(.saved) } label: {
            HStack(spacing: 16) {
                // The keychain's own case around the cover, like on Now (owner, 2026-12-05: not a grey border).
                cardCase {
                    Group {
                        if let data = bleManager.currentAlbumArt, let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            theme.background
                        }
                    }
                    .frame(width: KeychainMetrics.screenSide(for: 64), height: KeychainMetrics.screenSide(for: 64))
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    // The player's cover flies in here when Settings opens (and back out when it closes).
                    .background {
                        if let flight = coverFlight {
                            Color.clear.matchedGeometryEffect(id: "cover", in: flight.namespace, isSource: flight.atCard)
                        }
                    }
                    .opacity(coverFlight?.flying == true ? 0 : 1)
                }
                .frame(width: 64)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(bleManager.isConnected ? theme.spotify : theme.display)
                            .frame(width: 7, height: 7)
                        Text(bleManager.isConnected ? "Connected" : theme.id.text(.lookingForDisplay))
                            .themeText(.sheetTitle)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Text(cardDetail)
                        .themeText(.eyebrow)
                        .monospacedDigit()
                        .foregroundStyle(theme.inkFaint)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens what is saved on your box")
    }

    @ViewBuilder
    private func cardCase<Screen: View>(@ViewBuilder _ screen: @escaping () -> Screen) -> some View {
        if let housing = theme.housing {
            KeychainHousing(housing: housing, side: 64, linked: bleManager.isConnected, screen: screen)
        } else {
            screen()
        }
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
        .font(.system(size: 14, weight: .medium))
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
        .frame(minHeight: 54)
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

    private var statusLightValue: String {
        if bleManager.statusLedLevel == 0 { return "Off" }
        switch bleManager.songLight {
        case .album: return "Album colour"
        case .colour: return "One colour"
        case .rainbow: return "Rainbow"
        case .off: return "Off in songs"
        }
    }

    private var loadingValue: String {
        switch bleManager.loadingColour {
        case .gradient: return "Gradient"
        case .rainbow: return "Rainbow"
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
                Image(systemName: icon).font(.system(size: 11, weight: .medium))
                Text(title).themeText(.footnote)
            }
            .foregroundStyle(selected ? theme.ink : theme.inkSoft)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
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
            .frame(minHeight: 44)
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
                .frame(width: 20, height: 20)
                .padding(5)
        }
        .frame(width: 50, height: 30)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isOn)
    }
}
