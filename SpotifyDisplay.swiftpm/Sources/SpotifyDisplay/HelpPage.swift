import SwiftUI
import UIKit

/// Settings > Help: three live checks, then plain problems with short numbered fixes, then the versions and a
/// button that copies them for sending to the owner (owner, 2026-12-08: "a help section in settings").
struct HelpPage: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var ui
    @State private var open: Int?
    @State private var copied = false

    private struct Problem {
        let title: String
        let steps: [String]
    }

    private let problems: [Problem] = [
        Problem(title: "My box won't connect", steps: [
            "Switch Bluetooth on in iPhone Settings.",
            "Check the box is charged and switched on, and keep it close.",
            "Open this app again.",
            "If your box shows a 6-digit code, type it when the phone asks.",
            "If the code is refused: iPhone Settings > Bluetooth > Spotify Display > Forget This Device, then try again.",
        ]),
        Problem(title: "Nothing, or the wrong thing, shows", steps: [
            "Play a song in Spotify, then wait a few seconds.",
            "Look at the line under the cover on Now: it says if something failed.",
            "Open Settings > Your box: if it says Update your box, tap it.",
        ]),
        Problem(title: "The song words are missing", steps: [
            "On Now, press the Aa button to keep the words up.",
            "Or open Settings > Song details and switch on Title and artist.",
        ]),
        Problem(title: "Spotify is signed out", steps: [
            "Open Settings > Spotify and sign in again.",
            "Play something in the Spotify app. The box shows what plays there.",
        ]),
        Problem(title: "Covers are slow", steps: [
            "Keep the app open on your phone for the first songs.",
            "Songs you have played before come back from your box almost at once.",
            "Keep the phone close to the box.",
        ]),
        Problem(title: "What do the light colours mean?", steps: [
            "Blue: a cover that was already on your box.",
            "Orange: a cover is being sent.",
            "Green: done. Red: something went wrong.",
            "You can change the colours in Settings > Light.",
        ]),
    ]

    var body: some View {
        BoxSubpage(title: "Help") {
            BoxSection(label: "Right now", top: 18) {
                StatsPanel {
                    check("Bluetooth", on: bleManager.statusMessage != "Bluetooth unavailable")
                    StatsPanelRule()
                    check("Your box", on: bleManager.isConnected)
                    StatsPanelRule()
                    check("Spotify", on: spotifyManager.isAuthenticated)
                }
            }
            BoxSection(label: "Something wrong?") {
                StatsPanel {
                    ForEach(problems.indices, id: \.self) { i in
                        if i > 0 { StatsPanelRule() }
                        BoxButtonRow(row: BoxRow(title: problems[i].title, trailing: open == i ? .none : .chevron)) {
                            withAnimation(.easeOut(duration: 0.2)) { open = open == i ? nil : i }
                        }
                        if open == i { steps(problems[i].steps) }
                    }
                }
            }
            BoxSection(label: "About") {
                StatsPanel {
                    BoxRow(title: "App", value: appVersion, trailing: .none)
                    StatsPanelRule()
                    BoxRow(title: "Box software", value: bleManager.boardFirmwareBuild == nil ? "Not connected" : "Connected", trailing: .none)
                    StatsPanelRule()
                    BoxButtonRow(row: BoxRow(title: copied ? "Copied" : "Copy details", trailing: .none)) {
                        UIPasteboard.general.string = details
                        copied = true
                    }
                }
            }
        }
    }

    private func check(_ name: String, on: Bool) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(on ? Color.green : theme.destructive)
                .frame(width: 10 * ui, height: 10 * ui)
            Text(name)
                .themeText(.row)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            Text(on ? "On" : "Off")
                .themeText(.rowValue)
                .foregroundStyle(theme.inkSoft)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50 * ui)
        .accessibilityElement(children: .combine)
    }

    private func steps(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1)")
                        .themeText(.rowValue)
                        .foregroundStyle(theme.inkSoft)
                        .frame(width: 18 * ui, alignment: .trailing)
                    Text(lines[i])
                        .themeText(.row)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var details: String {
        """
        Spotify Display \(appVersion)
        Box software build: \(bleManager.boardFirmwareBuild.map(String.init) ?? "not connected")
        Box connected: \(bleManager.isConnected ? "yes" : "no")
        Spotify signed in: \(spotifyManager.isAuthenticated ? "yes" : "no")
        Status: \(bleManager.statusMessage)
        iOS: \(UIDevice.current.systemVersion)
        """
    }
}
