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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let id = ThemeID.from(themeRaw)
        let theme = id.theme(dark: isDark(id))
        ZStack {
            theme.background
                .ignoresSafeArea()
            screen
            if showIntro {
                LaunchIntro()
                    .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 1.06)))
                    .zIndex(1)
            }
        }
        .environment(\.theme, theme)
        .task {
            // About 1.6 s, like a short version of the box's power-on rainbow; the app keeps looking for
            // the box underneath the whole time, so this costs no connection time.
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.5)) { showIntro = false }
        }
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
        if spotifyManager.isAuthenticated {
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
