import Foundation

/// Settings > Reset: "Clear saved memory" (files only) and "Reset the app" (everything): wipes everything this app keeps on the phone and closes it, so the next start is
/// the first-launch setup (owner, 2026-12-08). The box is not touched: its saved covers and its pairing stay.
enum AppReset {
    /// Only the saved memory: photos, GIFs and the list of covers shown. Settings, Spotify sign-in and the box stay.
    static func clearSaved() {
        removeFiles()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    private static func removeFiles() {
        let fm = FileManager.default
        for dir in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory, .documentDirectory] {
            guard let base = fm.urls(for: dir, in: .userDomainMask).first,
                  let items = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { continue }
            for item in items { try? fm.removeItem(at: item) }
        }
    }

    @MainActor
    static func wipe(spotifyManager: SpotifyManager) {
        spotifyManager.signOut()
        removeFiles()
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
        }
        UserDefaults.standard.synchronize()
        // Every library keeps its list in memory, so closing is the one clean restart.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }
}
