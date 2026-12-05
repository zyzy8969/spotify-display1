import SwiftUI
import UIKit

@main
struct SpotifyDisplayApp: App {
    init() { BrandFonts.register() }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
