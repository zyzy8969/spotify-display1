import SwiftUI
import UIKit

@main
struct SpotifyDisplayApp: App {
    init() {
        BrandFonts.register()
        // First launch: day or night follows the phone's own appearance (owner, 2026-12-06). After that the
        // header / Settings switch decides, and the phone's setting no longer changes it.
        let key = ThemeID.darkStorageKey
        if UserDefaults.standard.object(forKey: key) == nil {
            // The screen's traits are the system's, never the app's own override.
            UserDefaults.standard.set(UIScreen.main.traitCollection.userInterfaceStyle != .light, forKey: key)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
