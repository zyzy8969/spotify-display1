import SwiftUI
import UIKit

// The Box tab's sub-pages (Figma frames 10 Status light, 13 Saved on your box, 14 Advanced, 18 Clear covers),
// pushed from `SettingsView`'s NavigationStack. Each starts with a "< Box" back link and a big title
// (`StatsSubpageHeader`), then mono-caps labels over flat square panels.

/// Where a row on "Your box" leads.
enum BoxRoute: Hashable {
    case statusLight, spotify, advanced, saved, stats
}

// MARK: - Shared pieces

/// A sub-page's frame: back link + title, then the content, scrolling, on the page colour.
struct BoxSubpage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(backTitle: "Settings", title: title) { dismiss() }
                content()
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// A mono-caps label with the content under it (Figma: 22 pt above the label, 8 pt to the panel).
struct BoxSection<Content: View>: View {
    let label: String
    var top: CGFloat = 22
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StatsEyebrow(text: label.uppercased())
            content()
        }
        .padding(.top, top)
    }
}

/// One panel row: title, optional value, an optional trailing mark (chevron, check, external link).
struct BoxRow: View {
    enum Trailing { case none, chevron, check, external }
    let title: String
    var value: String? = nil
    var trailing: Trailing = .chevron
    var titleColor: Color? = nil

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .themeText(.row)
                .foregroundStyle(titleColor ?? theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .themeText(.rowValue)
                    .monospacedDigit()
                    .foregroundStyle(theme.inkSoft)
                    .lineLimit(1)
            }
            switch trailing {
            case .none:
                EmptyView()
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.inkSoft)
                    .accessibilityHidden(true)
            case .check:
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    .accessibilityHidden(true)
            case .external:
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.inkSoft)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// A tappable panel row with the app's press feel.
struct BoxButtonRow: View {
    let row: BoxRow
    let action: () -> Void

    var body: some View {
        Button(action: action) { row }
            .buttonStyle(ThemedPressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(row.trailing == .check ? .isSelected : [])
    }
}

/// A text field on a flat panel with a 1 pt outline (Figma: GIPHY key, Client ID).
struct BoxField: View {
    let prompt: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundColor(theme.inkFaint))
            .themeText(.mono)
            .foregroundStyle(theme.ink)
            .keyboardType(.asciiCapable)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            .onSubmit(onSubmit)
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
    }
}

struct BoxFootnote: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .themeText(.footnote)
            .foregroundStyle(theme.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Status light (Figma 10)

/// What the box's inner light does (owner, 2026-12-04: "remove developer, and lets rework the whole calm
/// menu"; status light and loading colour are one page). On or off and how bright, a key of what each
/// colour means, then what it shows while a song plays and while a cover loads. Every choice goes to the
/// board at once (the same BLE calls as before; no protocol change). The developer lights are gone from
/// the app: opening this page puts a box still set to them back on the calm lights.
struct StatusLightPage: View {
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Light level (0...100 % of the board's safe maximum) to go back to when it is switched on again.
    @AppStorage("statusLightLastPercent") private var lastPercent: Double = 100
    @State private var percent: Double = 100
    /// Which gradient stop the wheel edits.
    @State private var stop = 0

    private enum Loading: Hashable { case one, gradient, rainbow }

    private var isOn: Bool { bleManager.statusLedLevel > 0 }

    var body: some View {
        BoxSubpage(title: "Light") {
            BoxSection(label: "Status light", top: 18) {
                StatsPanel {
                    Toggle(isOn: Binding(get: { isOn }, set: { on in
                        if on {
                            setPercent(max(5, lastPercent))
                            bleManager.setLightStyle(.consumer)
                        } else {
                            if percent >= 1 { lastPercent = percent }
                            setPercent(0)
                        }
                    })) {
                        Text("On")
                            .themeText(.row)
                            .foregroundStyle(theme.ink)
                    }
                    .toggleStyle(ThemedToggleStyle())
                    .padding(.leading, 16)
                    .padding(.trailing, 10)
                    .frame(minHeight: 54)
                    if isOn {
                        StatsPanelRule()
                        slider
                    }
                }
            }
            if isOn {
                legend
                songSection
                loadingSection
            }
            firmwareNotes
                .padding(.top, 14)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isOn)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: bleManager.songLight)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: bleManager.loadingColour)
        .onAppear {
            percent = (Double(bleManager.statusLedLevel) / 255 * 100).rounded()
            if percent >= 1 { lastPercent = percent }
            if bleManager.lightStyle == .developer { bleManager.setLightStyle(.consumer) }
            // While this page is open the board keeps pulsing the loading colour (BLE_PROTOCOL 1.21).
            bleManager.setLightPreview(true)
        }
        .onDisappear { bleManager.setLightPreview(false) }
    }

    /// What the colours mean, in the order they happen.
    private var legend: some View {
        BoxSection(label: "What it shows") {
            StatsPanel {
                legendRow(Color(hex: 0x0A84FF), "Looking for your phone")
                StatsPanelRule()
                legendRow(Color(hex: 0x1DB954), "Connected")
                StatsPanelRule()
                legendRow(nil, "A cover on its way", detail: "your loading colour")
                StatsPanelRule()
                legendRow(nil, "Playing", detail: "your song light")
            }
        }
    }

    private func legendRow(_ colour: Color?, _ title: String, detail: String? = nil) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(colour ?? Color.clear)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(colour == nil ? theme.rule : Color.clear,
                                                                  style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(title)
                .themeText(.row)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .themeText(.rowValue)
                    .foregroundStyle(theme.inkFaint)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    private func setPercent(_ value: Double) {
        percent = value
        let level = (min(100, max(0, value)) / 100 * 255).rounded()
        bleManager.setStatusLedLevel(UInt8(level))
    }

    private var slider: some View {
        HStack(spacing: 12) {
            Slider(value: Binding(get: { max(5, percent) }, set: { setPercent($0) }), in: 5...100, step: 5) {
                Text("Status light brightness")
            }
            .tint(theme.sliderTint)
            .accessibilityValue("\(Int(percent)) percent")
            Text("\(Int(percent))%")
                .themeText(.rowValue)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }

    // MARK: During a song

    private var songChoices: [(SongLight, String)] {
        [(.album, "Colour from the cover"), (.colour, "One colour I pick"), (.rainbow, "Slow rainbow"), (.off, "Off")]
    }

    private var songSection: some View {
        BoxSection(label: "While a song plays") {
            StatsPanel {
                ForEach(songChoices.indices, id: \.self) { index in
                    let choice = songChoices[index]
                    if index > 0 { StatsPanelRule() }
                    BoxButtonRow(row: BoxRow(title: choice.1,
                                             trailing: bleManager.songLight == choice.0 ? .check : .none)) {
                        bleManager.setSongLight(choice.0)
                    }
                }
            }
            if bleManager.songLight == .colour {
                colourPanel(selected: bleManager.songLightHex) { bleManager.setSongLightColour($0) }
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
            if bleManager.songLight == .album {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(hex: bleManager.albumLightHex))
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                    BoxFootnote(text: "Now: picked from the cover on your box. Black-and-white covers get white.")
                }
            }
        }
    }

    // MARK: Loading colour

    private var loading: Loading {
        switch bleManager.loadingColour {
        case .gradient: return .gradient
        case .rainbow: return .rainbow
        default: return .one
        }
    }

    private var loadingBinding: Binding<Loading> {
        Binding(get: { loading }, set: { newValue in
            switch newValue {
            case .one: bleManager.setCustomLoadingColour(bleManager.customLoadingHex)
            case .gradient: bleManager.setGradient(bleManager.gradientHexes)
            case .rainbow: bleManager.setLoadingColour(.rainbow)
            }
        })
    }

    private var loadingLabel: String {
        loading == .gradient
            ? "While a cover loads · \(bleManager.gradientHexes.count) of \(LoadingColour.gradientMax)"
            : "While a cover loads"
    }

    private var loadingSection: some View {
        BoxSection(label: loadingLabel) {
            BoxSegmented(selection: loadingBinding,
                         options: [(Loading.one, "One colour"), (Loading.gradient, "Gradient"), (Loading.rainbow, "Rainbow")])
            switch loading {
            case .one:
                colourPanel(selected: bleManager.customLoadingHex) { bleManager.setCustomLoadingColour($0) }
            case .gradient:
                gradientPanel
            case .rainbow:
                BoxFootnote(text: "The light turns through every colour while a cover loads.")
            }
        }
    }

    /// Gradient stops as squares (the one being edited is outlined), + to add one, the wheel edits the
    /// outlined one, Remove drops it.
    private var gradientPanel: some View {
        let hexes = bleManager.gradientHexes
        let current = min(stop, max(0, hexes.count - 1))
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(hexes.indices, id: \.self) { i in
                    Button { stop = i } label: {
                        square(Color(hex: hexes[i]), selected: i == current)
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("Gradient colour \(i + 1)")
                    .accessibilityAddTraits(i == current ? .isSelected : [])
                }
                if hexes.count < LoadingColour.gradientMax {
                    Button {
                        let last = hexes.last ?? 0xFF0000
                        let i = LightPalette.swatches.firstIndex { $0.hex == last } ?? -1
                        let next = LightPalette.swatches[(i + 1) % LightPalette.swatches.count].hex
                        bleManager.setGradient(hexes + [next])
                        stop = hexes.count
                    } label: {
                        RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                            .stroke(theme.rule, lineWidth: 1)
                            .frame(width: 40, height: 40)
                            .overlay(Image(systemName: "plus")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(theme.ink))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("Add a gradient colour")
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .bottom) {
                LEDColourWheelInline(hex: hexes.isEmpty ? 0xFF0000 : hexes[current], side: 120) { hex in
                    var list = bleManager.gradientHexes
                    guard current < list.count else { return }
                    list[current] = hex
                    bleManager.setGradient(list)
                }
                Spacer(minLength: 0)
                if hexes.count > 1 {
                    Button {
                        var list = hexes
                        list.remove(at: current)
                        bleManager.setGradient(list)
                        stop = max(0, current - 1)
                    } label: {
                        Text("Remove")
                            .themeText(.rowValue)
                            .foregroundStyle(theme.destructive)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("Remove gradient colour \(current + 1)")
                }
            }
            BoxFootnote(text: "The light fades from each colour to the next while a cover loads, 1 s per colour.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    /// Palette squares and the wheel, for one colour.
    private func colourPanel(selected: UInt32, set: @escaping (UInt32) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 10), count: 6),
                      alignment: .leading, spacing: 10) {
                ForEach(LightPalette.swatches, id: \.hex) { swatch in
                    Button { set(swatch.hex) } label: {
                        square(Color(hex: swatch.hex), selected: swatch.hex == selected)
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel(swatch.name)
                    .accessibilityAddTraits(swatch.hex == selected ? .isSelected : [])
                }
            }
            LEDColourWheelInline(hex: selected, side: 120, onChange: set)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    private func square(_ colour: Color, selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(colour)
            .frame(width: 40, height: 40)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(selected ? theme.ink : theme.rule,
                                                              lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var firmwareNotes: some View {
        if bleManager.isConnected && !bleManager.boardSupportsStatusLed {
            BoxFootnote(text: "Your box's firmware has no light control yet. Update your box.")
        } else if bleManager.isConnected && !bleManager.boardSupportsLights {
            BoxFootnote(text: "Your box's firmware is too old for these lights. Update your box.")
        }
    }
}

// MARK: - Spotify

struct SpotifyAccountPage: View {
    @ObservedObject var spotifyManager: SpotifyManager
    @Environment(\.theme) private var theme
    @State private var isSigningIn = false
    @State private var confirmSignOut = false

    var body: some View {
        BoxSubpage(title: "Spotify") {
            BoxSection(label: "Account", top: 18) {
                StatsPanel {
                    BoxRow(title: spotifyManager.isAuthenticated ? "Signed in" : "Signed out", trailing: .none)
                    StatsPanelRule()
                    BoxButtonRow(row: BoxRow(title: spotifyManager.isAuthenticated ? "Sign in again" : "Sign in with Spotify",
                                             value: isSigningIn ? "…" : nil)) {
                        guard !isSigningIn else { return }
                        isSigningIn = true
                        Task {
                            await spotifyManager.signInWithSpotify()
                            isSigningIn = false
                        }
                    }
                    if spotifyManager.isAuthenticated {
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Sign out", trailing: .none, titleColor: theme.destructive)) {
                            confirmSignOut = true
                        }
                    }
                }
            }
            if let error = spotifyManager.lastError, !error.isEmpty {
                BoxFootnote(text: error).padding(.top, 10)
            }
            BoxFootnote(text: "Sign-in stays on this phone. Your box keeps everything it has saved.")
                .padding(.top, 10)
        }
        .alert("Sign out of Spotify?", isPresented: $confirmSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { spotifyManager.signOut() }
        } message: {
            Text("You'll need to sign in again to see what's playing.")
        }
    }
}

// MARK: - Advanced (Figma 14)

struct AdvancedPage: View {
    @ObservedObject var spotifyManager: SpotifyManager
    @Environment(\.theme) private var theme
    @AppStorage(GiphyClient.keyDefaultsKey) private var giphyKey = ""
    @State private var clientID = ""
    @State private var savedNote: String?

    var body: some View {
        BoxSubpage(title: "Advanced") {
            BoxSection(label: "GIPHY key (development only)", top: 18) {
                BoxField(prompt: "Paste a GIPHY key", text: $giphyKey)
                BoxFootnote(text: GiphyClient.apiKey == nil
                            ? "This build has no GIPHY key. One pasted here turns GIF search on while testing."
                            : "Builds have their own key. This only overrides it while testing.")
            }
            BoxSection(label: "Spotify Client ID") {
                BoxField(prompt: "Override (optional)", text: $clientID) { saveClientID() }
                HStack(spacing: 18) {
                    smallButton("Save") { saveClientID() }
                    smallButton("Use built-in") {
                        clientID = ""
                        saveClientID()
                    }
                    if let savedNote {
                        Text(savedNote)
                            .themeText(.footnote)
                            .foregroundStyle(theme.spotify)
                            .transition(.opacity)
                    }
                }
                BoxFootnote(text: "Now using \(spotifyManager.clientIdSourceDescription). Add the redirect URI below in the Spotify Developer Dashboard.")
                Text("spotifydisplay://callback")
                    .themeText(.mono)
                    .foregroundStyle(theme.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 2).fill(theme.artSurface))
            }
            StatsPanel {
                if let url = URL(string: "https://developer.spotify.com/dashboard") {
                    Link(destination: url) {
                        BoxRow(title: "Open the Spotify Dashboard", trailing: .external)
                    }
                    .buttonStyle(ThemedPressStyle())
                    StatsPanelRule()
                }
                BoxRow(title: "App build",
                       value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
                       trailing: .none)
            }
            .padding(.top, 22)
        }
        .onAppear { clientID = spotifyManager.storedClientIdOverride }
    }

    private func saveClientID() {
        spotifyManager.saveClientId(clientID)
        withAnimation(.easeOut(duration: 0.2)) { savedNote = "Saved" }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(.easeOut(duration: 0.2)) { savedNote = nil }
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }
}

// MARK: - Saved on your box (Figma 13)

/// Covers, photos and GIFs (from the owner's videos) saved on the box's card, newest first, from the
/// phone's own record (`ShownCovers`): the board reports only how many it keeps, not which.
struct SavedOnBoxPage: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject private var store = ShownCovers.shared
    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var show: Filter = .all
    /// The tile tapped: its details sheet (owner, 2026-12-05).
    @State private var selected: ShownCovers.Entry?

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All", songs = "Songs", photos = "Photos", gifs = "GIFs"
        var id: String { rawValue }
        func includes(_ kind: ShownCovers.Kind) -> Bool {
            switch self {
            case .all: return true
            case .songs: return kind == .song
            case .photos: return kind == .photo
            case .gifs: return kind == .gif
            }
        }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3)

    var body: some View {
        BoxSubpage(title: "Saved on your box") {
            StatsTileRow(items: [
                StatsTileItem(value: bleManager.sdCacheEntryCount.map { $0.formatted() } ?? "—", caption: "On the card"),
                StatsTileItem(value: store.entries.count.formatted(), caption: "Listed here"),
            ], spacing: 8)
            .padding(.top, 18)
            Text(bleManager.isConnected ? "SONGS, PHOTOS AND GIFS ON THE CARD" : "NOT CONNECTED")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .padding(.top, 10)
            filterRow
                .padding(.top, 16)
            search
                .padding(.top, 10)
            if filtered.isEmpty {
                BoxFootnote(text: emptyText)
                    .padding(.top, 20)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(filtered) { entry in
                        Button { selected = entry } label: { cell(entry) }
                            .buttonStyle(ThemedPressStyle())
                            .accessibilityHint("Shows when it was on your box and its file on the card")
                    }
                }
                .padding(.top, 14)
                // Redraw cells when a thumbnail lands.
                .id(store.thumbsVersion)
            }
        }
        .sheet(item: $selected) { entry in
            SavedItemSheet(entry: entry, image: store.thumbnail(for: entry.id))
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }

    private var filtered: [ShownCovers.Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return store.entries.filter { entry in
            guard show.includes(entry.resolvedKind) else { return false }
            guard !q.isEmpty else { return true }
            return entry.title.localizedCaseInsensitiveContains(q) || entry.artist.localizedCaseInsensitiveContains(q)
        }
    }

    private var emptyText: String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Nothing saved matches \u{201C}\(query)\u{201D}."
        }
        switch show {
        case .all: return "Covers, photos and GIFs show up here once your box has shown them."
        case .songs: return "Covers show up here once your box has shown them."
        case .photos: return "Photos show up here once you send one to your box."
        case .gifs: return "GIFs made from your videos show up here once your box has played them. GIPHY GIFs are never saved."
        }
    }

    /// All · Songs · Photos · GIFs, one tap each.
    private var filterRow: some View {
        HStack(spacing: 6) {
            ForEach(Filter.allCases) { option in
                let on = option == show
                Button { show = option } label: {
                    Text(option.rawValue)
                        .themeText(.footnote)
                        .foregroundStyle(on ? theme.background : theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                            .fill(on ? theme.ink : theme.artSurface))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.easeOut(duration: 0.15), value: show)
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.inkSoft)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search").foregroundColor(theme.inkSoft))
                .themeText(.row)
                .foregroundStyle(theme.ink)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel("Search what's saved")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.inkFaint)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    private func cell(_ entry: ShownCovers.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image = store.thumbnail(for: entry.id) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        theme.artSurface
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    // Like the GIF tag on the GIFs page: says what this tile is.
                    if entry.resolvedKind != .song {
                        Text(entry.resolvedKind == .gif ? "GIF" : "PHOTO")
                            .themeText(.eyebrow)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.65))
                            .padding(5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
            Text(entry.title)
                .themeText(.footnote)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            Text(Self.age(entry.lastShown))
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.resolvedKind == .song
                            ? "\(entry.title), \(entry.artist), \(Self.age(entry.lastShown))"
                            : "\(entry.title), \(Self.age(entry.lastShown))")
    }

    /// "TODAY", "YESTERDAY", "3 D AGO", "5 W AGO", "4 MO AGO".
    static func age(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "TODAY" }
        if cal.isDateInYesterday(date) { return "YESTERDAY" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day ?? 0
        if days < 14 { return "\(days) D AGO" }
        if days < 60 { return "\(days / 7) W AGO" }
        return "\(days / 30) MO AGO"
    }
}

// MARK: - One saved item

/// What the box knows about one saved cover, photo or GIF: the picture, when it was on the box, how
/// it got there the last time and its file on the card (owner, 2026-12-05: "see what time and cache
/// name and details"). Things recorded before this page existed show a dash.
struct SavedItemSheet: View {
    let entry: ShownCovers.Entry
    let image: UIImage?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(kindLabel)
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.inkFaint)
                    Spacer()
                    Button("Done") { dismiss() }
                        .themeText(.button)
                        .foregroundStyle(theme.headerLink)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                }
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            theme.artSurface
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
                    .frame(maxWidth: 220)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
                Text(entry.title)
                    .themeText(.sheetTitle)
                    .foregroundStyle(theme.ink)
                    .padding(.top, 18)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .themeText(.row)
                        .foregroundStyle(theme.inkSoft)
                        .padding(.top, 2)
                }
                StatsPanel {
                    row("Last on your box", Self.when(entry.lastShown))
                    StatsPanelRule()
                    row("First on your box", entry.firstShown.map(Self.when) ?? "\u{2014}")
                    StatsPanelRule()
                    row("Times shown", entry.timesShown.map { $0.formatted() } ?? "\u{2014}")
                    StatsPanelRule()
                    row("Last time", lastTime)
                    StatsPanelRule()
                    row("Transition", entry.lastTransition ?? "\u{2014}")
                }
                .padding(.top, 18)
                StatsEyebrow(text: "On the memory card")
                    .padding(.top, 20)
                    .padding(.bottom, 6)
                StatsPanel {
                    monoRow("Cache key", entry.cacheKey ?? "\u{2014}")
                    StatsPanelRule()
                    monoRow("File", entry.cardPath ?? "\u{2014}")
                }
                if entry.cacheKey == nil {
                    Text("The key and file are recorded from the next time it shows on your box.")
                        .themeText(.footnote)
                        .foregroundStyle(theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, theme.margin)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(theme.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }

    private var kindLabel: String {
        switch entry.resolvedKind {
        case .song: return "SONG COVER"
        case .photo: return "PHOTO"
        case .gif: return "GIF"
        }
    }

    private var subtitle: String {
        [entry.artist, entry.album ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// "From the card · 0.3 s" or "Sent new · 1.8 s · 62 KB".
    private var lastTime: String {
        guard let fromCard = entry.lastFromCard else { return "\u{2014}" }
        var parts = [fromCard ? "From the card" : "Sent new"]
        if let ms = entry.lastMs { parts.append(String(format: "%.1f s", Double(ms) / 1000)) }
        if !fromCard, let bytes = entry.lastBytes, bytes > 0 { parts.append("\(max(1, bytes / 1024)) KB") }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// "Today 14:32", "Yesterday 09:05", "3 Dec 2026, 18:20".
    static func when(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .themeText(.rowValue)
                .foregroundStyle(theme.inkSoft)
            Spacer(minLength: 8)
            Text(value)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    /// Long hex and paths: label above, the value in mono on its own line, selectable to copy.
    private func monoRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .themeText(.rowValue)
                .foregroundStyle(theme.inkSoft)
            Text(value)
                .themeText(.mono)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Clear covers (Figma 18)

/// The bottom sheet that confirms clearing the box's card: a red warning square, the count, what is
/// lost, a red Clear and a Cancel.
struct ClearCoversSheet: View {
    let count: Int?
    let onClear: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                .stroke(theme.destructive, lineWidth: 1.5)
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(theme.destructive))
                .accessibilityHidden(true)
            Text(count.map { "Clear \($0.formatted()) covers?" } ?? "Clear saved covers?")
                .themeText(.sheetTitle)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text("Every cover, photo and GIF saved on your box's memory card is removed. They're sent again the next time they play.")
                .themeText(.row)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button {
                onClear()
                dismiss()
            } label: {
                Text("Clear covers")
                    .themeText(.button)
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.destructive))
            }
            .buttonStyle(ThemedPressStyle())
            Button { dismiss() } label: {
                Text("Cancel")
                    .themeText(.button)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.background))
            }
            .buttonStyle(ThemedPressStyle())
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.artSurface.ignoresSafeArea())
        .presentationDetents([.height(400)])
        .presentationDragIndicator(.hidden)
    }
}
