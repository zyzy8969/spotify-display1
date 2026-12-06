import SwiftUI
import UIKit

/// Root view. Owns the two managers (behaviour unchanged from before the theme work) and picks
/// the screen; every screen reads its look from `\.theme`.
///
/// Safe areas: only the background ignores them. All controls sit inside the safe area, so the
/// header clears the status bar / Dynamic Island and the bottom row clears the home indicator.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bleManager = BLEManager()
    @StateObject private var spotifyManager = SpotifyManager()
    @State private var panel: Panel?
    @AppStorage(ThemeID.storageKey) private var themeRaw = ThemeID.fallback.rawValue
    /// Night switch per theme (Settings > Theme). Keys and defaults match `ThemeID.darkKey/defaultDark`.
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true
    /// The launch intro (Figma "00a Launch") is up. Every launch.
    @State private var showIntro = true
    /// Where the header's logo is, for the intro to land on.
    @State private var introTarget = IntroTarget()
    /// The intro's logo has started flying: the app's pieces move in.
    @State private var introRevealed = false
    /// First-launch setup is finished or skipped (`OnboardingView`).
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let id = ThemeID.from(themeRaw)
        let theme = id.theme(dark: isDark(id))
        ZStack {
            theme.background
                .ignoresSafeArea()
            // iPad / Mac / wide windows: one centred column, never wider than a big phone's layout allows
            // (`ArtMetrics.maxColumn`); phones are narrower than the cap, so nothing changes there.
            screen
                .frame(maxWidth: ArtMetrics.maxColumn)
                .frame(maxWidth: .infinity)
            if showIntro {
                // About 2.3 s: the rainbow stops on white and the logo flies into the header. The app keeps
                // looking for the box underneath the whole time, so this costs no connection time.
                LaunchIntro(target: introTarget, onReveal: { introRevealed = true }) { fade in
                    if fade {
                        withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.4)) { showIntro = false }
                    } else {
                        showIntro = false  // landed: the header's own logo is in the same place
                    }
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .environment(\.theme, theme)
        .environment(\.introCovering, showIntro)
        .environment(\.introHidesApp, showIntro && !introRevealed)
        .onPreferenceChange(IntroTargetKey.self) { introTarget = $0 }
        .sheet(item: $panel) { panel in
            sheetContent(panel)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
                // Settings and the transition picker are full-height tasks. Lifetime stats open from
                // Settings; nerd mode shows the live details and session log on Now Playing.
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        }
        .onAppear {
            bleManager.startScanning()
            spotifyManager.startMonitoring(bleManager: bleManager)
            // Records which covers the box shows, for Box > Saved on your box.
            ShownCovers.shared.attach(bleManager: bleManager, spotifyManager: spotifyManager)
        }
        // The box's own screens follow day / night too (BLE_PROTOCOL 1.33).
        .onChange(of: boxDark) { _ in bleManager.applyBoardTheme() }
        .onChange(of: scenePhase) { newPhase in
            spotifyManager.scenePhaseDidChange(newPhase)
        }
        .onDisappear {
            spotifyManager.stopMonitoring()
        }
        .preferredColorScheme(theme.colorScheme)
    }

    private func isDark(_ id: ThemeID) -> Bool {
        boxDark
    }

    @ViewBuilder
    private var screen: some View {
        if !onboardingDone {
            // Right after the intro on first launch (owner, 2026-12-06); the app keeps scanning underneath.
            OnboardingView(bleManager: bleManager, spotifyManager: spotifyManager) {
                withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.35)) { onboardingDone = true }
            }
            .transition(.opacity)
        } else if spotifyManager.isAuthenticated {
            NowPlayingScreen(
                bleManager: bleManager,
                spotifyManager: spotifyManager,
                onOpen: { panel = $0 }
            )
        } else {
            SignedOutScreen(
                bleManager: bleManager,
                spotifyManager: spotifyManager,
                onOpen: { panel = $0 }
            )
        }
    }

    @ViewBuilder
    private func sheetContent(_ panel: Panel) -> some View {
        switch panel {
        case .settings:
            SettingsView(spotifyManager: spotifyManager, bleManager: bleManager)
        case .transitions:
            TransitionPickerView(bleManager: bleManager)
        }
    }
}
