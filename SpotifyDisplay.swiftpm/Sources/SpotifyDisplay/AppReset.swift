import Foundation

/// Settings > Reset: "Clear saved memory" (files only) and "Reset the app" (everything): both wipe, then close the
/// app, so the next start reads clean state (owner, 2026-12-08). The box is not touched: its saved covers and its
/// pairing stay.
///
/// Demo tools (Advanced > Demo, for showing the box and app to people; not meant for the released app):
/// `startDemo` keeps the Spotify sign-in and the GIPHY key, backs up your own settings and files once, and starts
/// over at setup; `restoreMine` puts that backup back.
enum AppReset {
    /// Only the saved memory: photos, GIFs and the list of covers shown. Settings, Spotify sign-in and the box stay.
    static func clearSaved() {
        removeFiles()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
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

    // MARK: Demo

    private static let backupName = "DemoBackup"
    /// Kept through a demo restart: the GIPHY key and the Spotify Client ID override (the sign-in itself is in the Keychain).
    private static let keptKeys = [GiphyClient.keyDefaultsKey, "spotify_client_id"]

    private static var appSupport: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
    private static var backupURL: URL? { appSupport?.appendingPathComponent(backupName) }

    static var hasDemoBackup: Bool {
        guard let url = backupURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Starts over at setup with Spotify and GIPHY still connected. Your own settings are backed up the first time
    /// (a second demo does not overwrite them with the last guest's).
    static func startDemo() {
        if !hasDemoBackup { backUpMine() }
        let defaults = UserDefaults.standard
        let kept = keptKeys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }
        removeFiles()
        if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }
        for (key, value) in kept { defaults.set(value, forKey: key) }
        defaults.set(false, forKey: Onboarding.doneKey)
        defaults.synchronize()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    /// Puts the backed-up settings and files back, then closes the app.
    static func restoreMine() {
        guard hasDemoBackup, let backup = backupURL, let support = appSupport else { return }
        let fm = FileManager.default
        removeFiles()
        let files = backup.appendingPathComponent("files")
        if let items = try? fm.contentsOfDirectory(at: files, includingPropertiesForKeys: nil) {
            for item in items { try? fm.copyItem(at: item, to: support.appendingPathComponent(item.lastPathComponent)) }
        }
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
            if let data = try? Data(contentsOf: backup.appendingPathComponent("defaults.plist")),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                for (key, value) in plist { UserDefaults.standard.set(value, forKey: key) }
            }
        }
        UserDefaults.standard.synchronize()
        try? fm.removeItem(at: backup)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    private static func backUpMine() {
        guard let backup = backupURL, let support = appSupport else { return }
        let fm = FileManager.default
        let files = backup.appendingPathComponent("files")
        try? fm.createDirectory(at: files, withIntermediateDirectories: true)
        if let items = try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent != backupName {
                try? fm.copyItem(at: item, to: files.appendingPathComponent(item.lastPathComponent))
            }
        }
        if let id = Bundle.main.bundleIdentifier, let domain = UserDefaults.standard.persistentDomain(forName: id),
           let data = try? PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0) {
            try? data.write(to: backup.appendingPathComponent("defaults.plist"))
        }
    }

    /// Deletes what the app keeps, but never the demo backup.
    private static func removeFiles() {
        let fm = FileManager.default
        for dir in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory, .documentDirectory] {
            guard let base = fm.urls(for: dir, in: .userDomainMask).first,
                  let items = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { continue }
            for item in items where item.lastPathComponent != backupName { try? fm.removeItem(at: item) }
        }
    }
}
