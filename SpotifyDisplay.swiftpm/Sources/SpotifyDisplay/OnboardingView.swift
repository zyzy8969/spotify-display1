import SwiftUI
import UIKit

/// First-launch setup (owner, 2026-12-06; Figma section "1 · First launch"): right after the intro, then
/// connect the box, sign in to Spotify, the light while a cover loads and while a song plays, transitions,
/// done. Not a tutorial: every step already has its default, "Skip this step" keeps it and "Skip all" ends
/// here with every default. Shown once (`Onboarding.doneKey`); Settings › Advanced › "Set up the box again"
/// shows it again.
enum Onboarding {
    static let doneKey = "onboardingDone"
}

struct OnboardingView: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager
    let onDone: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TransitionPrefs.storageKey) private var disabledRaw = ""

    private enum Step: Int, CaseIterable { case welcome, connect, spotify, loadingLight, songLight, transitions, done }
    private static let counted = 6  // steps after the welcome

    @State private var step: Step = .welcome
    @State private var forward = true
    @State private var signingIn = false
    @State private var fadeStop = 0
    @State private var songStop = 0
    @State private var showSwipe = false
    @State private var showList = false

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome { topBar.padding(.horizontal, theme.margin) }
            page
                .id(step)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            bottomBar
                .padding(.horizontal, theme.margin)
                .padding(.bottom, 12)
        }
        .background(theme.background.ignoresSafeArea())
        .sheet(isPresented: $showSwipe) {
            TransitionSwipeView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        .sheet(isPresented: $showList) {
            TransitionPickerView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        // The swipe deck leaves sending to its opener: send the new mask from here.
        .onChange(of: disabledRaw) { _ in bleManager.applyTransitionPrefs() }
        // On the light steps the box keeps pulsing the loading light, so the choice shows on it.
        .onChange(of: step) { now in bleManager.setLightPreview(now == .loadingLight) }
        .onDisappear { bleManager.setLightPreview(false) }
    }

    // MARK: Chrome

    /// Back, six progress bars, "Skip all".
    private var topBar: some View {
        HStack(spacing: 12) {
            Button { go(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17 * ui, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .frame(width: 44 * ui, height: 44 * ui, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
            .accessibilityLabel("Back")
            HStack(spacing: 5) {
                ForEach(1...Self.counted, id: \.self) { i in
                    Rectangle()
                        .fill(i <= step.rawValue ? theme.ink : theme.rule)
                        .frame(height: 3)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue) of \(Self.counted)")
            Button { finish() } label: {
                Text("Skip all")
                    .themeText(.rowValue)
                    .foregroundStyle(theme.inkSoft)
                    .frame(minHeight: 44 * ui)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
            .accessibilityHint("Ends setup with the defaults")
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 6) {
            switch step {
            case .welcome:
                primary("Set up") { go(1) }
                secondary("Skip, use the defaults") { finish() }
            case .spotify where !spotifyManager.isAuthenticated:
                primary(signingIn ? "Signing in\u{2026}" : "Sign in with Spotify", fill: theme.spotify) { signIn() }
                secondary("Skip this step") { go(1) }
            case .done:
                primary("Open Spotify") {
                    finish()
                    SpotifyApp.open()
                }
                secondary("Go to the app") { finish() }
            default:
                primary("Continue", dim: step == .connect && !bleManager.isConnected) { go(1) }
                secondary("Skip this step") { go(1) }
            }
        }
    }

    private func primary(_ title: String, fill: Color? = nil, dim: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.button)
                .foregroundStyle(fill == nil ? theme.onPrimary : Color.black)
                .frame(maxWidth: .infinity, minHeight: 54 * ui)
                .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(fill ?? theme.primaryFill))
                .opacity(dim ? 0.35 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(theme.inkSoft)
                .frame(maxWidth: .infinity, minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }

    private func heading(_ title: String, _ lead: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            StatsEyebrow(text: "STEP \(step.rawValue) OF \(Self.counted)")
            Text(title)
                .themeText(.heading)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(lead)
                .themeText(.lead)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 14)
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome: welcome
        case .connect: connect
        case .spotify: spotify
        case .loadingLight:
            scrolling {
                heading("While a cover loads", "The light on your box while a new cover is on its way. It shows on your box now.")
                LoadingLightChooser(bleManager: bleManager, stop: $fadeStop)
                    .environment(\.lightCompact, true)
                    .padding(.top, 18)
            }
        case .songLight:
            scrolling {
                heading("While a song plays", "The light while the cover is up.")
                SongLightChooser(bleManager: bleManager, stop: $songStop)
                    .environment(\.lightCompact, true)
                    .padding(.top, 18)
            }
        case .transitions: transitions
        case .done: done
        }
    }

    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, theme.margin)
                .padding(.bottom, 20)
        }
        .bouncesOnlyWhenNeeded()
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 4).stroke(theme.ink, lineWidth: 6)
                RoundedRectangle(cornerRadius: 1).fill(theme.ink)
                    .frame(width: 15, height: 15)
                    .offset(x: 9, y: 9)
            }
            .frame(width: 60, height: 60)
            .accessibilityHidden(true)
            Text("the box")
                .themeText(.heading)
                .foregroundStyle(theme.ink)
                .padding(.top, 20)
            Text("Your music, on your keys.")
                .themeText(.lead)
                .foregroundStyle(theme.inkSoft)
                .padding(.top, 8)
            Spacer()
            Text("Connect, sign in, light, transitions. Change any of it later in Settings.")
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
    }

    private var connect: some View {
        scrolling {
            heading("Connect your box", "Switch it on and keep it close. It connects on its own.")
            ZStack {
                if !bleManager.isConnected { PulseRings(side: 190 * ui, color: theme.display) }
                BoxScreenMirror(kind: bleManager.isConnected ? .ready : .searching, side: 170 * ui)
                    .frame(width: 170 * ui, height: 170 * ui)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x1C1B19)))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 34)
            statusRow(on: bleManager.isConnected,
                      title: bleManager.isConnected ? "Connected" : "Looking for your box\u{2026}",
                      detail: bleManager.isConnected ? "the box" : "Bluetooth is needed to send covers")
                .padding(.top, 34)
        }
    }

    private var spotify: some View {
        scrolling {
            heading("Sign in to Spotify", "So the box knows what is playing. Nothing is posted and nothing changes in Spotify.")
            statusRow(on: bleManager.isConnected, title: "Box", detail: bleManager.isConnected ? "Connected" : "Not connected")
                .padding(.top, 30)
            statusRow(on: spotifyManager.isAuthenticated, title: "Spotify",
                      detail: spotifyManager.isAuthenticated ? "Signed in" : "Not signed in yet")
                .padding(.top, 8)
            if let error = spotifyManager.lastError, !error.isEmpty, !spotifyManager.isAuthenticated {
                BoxFootnote(text: error).padding(.top, 10)
            }
        }
    }

    private var transitions: some View {
        let on = TransitionPrefs.enabledCount(disabledRaw: disabledRaw)
        return scrolling {
            heading("Transitions", "How one cover turns into the next. \(on) of \(TransitionCatalog.all.count) are on; one is picked at random for each song.")
            VStack(spacing: 8) {
                choice("Swipe through them", "Watch each one, keep it or switch it off", icon: "rectangle.stack") { showSwipe = true }
                choice("Pick from a list", "Every transition at once, with its speed", icon: "square.grid.3x3") { showList = true }
            }
            .padding(.top, 22)
        }
    }

    private var done: some View {
        scrolling {
            heading("You\u{2019}re set", "Play a song and it shows up on your box.")
            StatsPanel {
                summary("Box", bleManager.isConnected ? "Connected" : "Not connected")
                StatsPanelRule()
                summary("Spotify", spotifyManager.isAuthenticated ? "Signed in" : "Not signed in")
                StatsPanelRule()
                summary("While a cover loads", loadingTitle)
                StatsPanelRule()
                summary("While a song plays", songTitle)
                StatsPanelRule()
                summary("Transitions", "\(TransitionPrefs.enabledCount(disabledRaw: disabledRaw)) on")
            }
            .padding(.top, 24)
        }
    }

    // MARK: Pieces

    private func statusRow(on: Bool, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 1)
                .fill(on ? theme.spotify : theme.display)
                .frame(width: 8 * ui, height: 8 * ui)
            Text(title).themeText(.row).foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            Text(detail).themeText(.rowValue).foregroundStyle(theme.inkSoft).lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54 * ui)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .accessibilityElement(children: .combine)
    }

    private func choice(_ title: String, _ detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18 * ui, weight: .medium))
                    .foregroundStyle(theme.ink)
                    .frame(width: 32 * ui)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).themeText(.row).foregroundStyle(theme.ink)
                    Text(detail).themeText(.footnote).foregroundStyle(theme.inkFaint)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13 * ui, weight: .semibold))
                    .foregroundStyle(theme.inkSoft)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityElement(children: .combine)
    }

    private func summary(_ title: String, _ value: String) -> some View {
        BoxRow(title: title, value: value, trailing: .none)
    }

    private var loadingTitle: String {
        switch bleManager.loadingColour {
        case .gradient: return "Fade"
        case .rainbow: return "Rainbow"
        case .none: return "None"
        default: return "One colour"
        }
    }

    private var songTitle: String {
        switch bleManager.songLight {
        case .album: return "Match the cover"
        case .colour: return "One colour"
        case .fade: return "Fade"
        case .rainbow: return "Rainbow"
        case .off: return "Off"
        }
    }

    // MARK: Moves

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        forward = delta > 0
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.9)) { step = next }
    }

    private func signIn() {
        guard !signingIn else { return }
        signingIn = true
        Task {
            await spotifyManager.signInWithSpotify()
            signingIn = false
        }
    }

    private func finish() {
        bleManager.setLightPreview(false)
        onDone()
    }
}
