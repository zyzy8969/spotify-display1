import Foundation

/// Settings > Reset the app: wipes everything this app keeps on the phone and closes it, so the next start is
/// the first-launch setup (owner, 2026-12-08). The box is not touched: its saved covers and its pairing stay.
enum AppReset {
    @MainActor
    static func wipe(spotifyManager: SpotifyManager) {
        spotifyManager.signOut()
        let fm = FileManager.default
        for dir in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory, .documentDirectory] {
            guard let base = fm.urls(for: dir, in: .userDomainMask).first,
                  let items = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { continue }
            for item in items { try? fm.removeItem(at: item) }
        }
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
        }
        UserDefaults.standard.synchronize()
        // Every library keeps its list in memory, so closing is the one clean restart.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }
}
