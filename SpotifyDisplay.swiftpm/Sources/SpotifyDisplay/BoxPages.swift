import SwiftUI
import UIKit

// The Box tab's sub-pages (Figma frames 10 Status light, 13 Saved on your box, 14 Advanced, 18 Clear covers),
// pushed from `SettingsView`'s NavigationStack. Each starts with a "< Box" back link and a big title
// (`StatsSubpageHeader`), then mono-caps labels over flat square panels.

/// Where a row on "Your box" leads.
enum BoxRoute: Hashable {
    case statusLight, songDetails, spotify, advanced, saved, stats, help
}

// MARK: - Shared pieces

/// A sub-page's frame: back link + title, then the content, scrolling, on the page colour.
struct BoxSubpage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var ui

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(backTitle: "Settings", title: title) { dismiss() }
                // Large screens: the sections side by side, so the page fits without scrolling.
                PageColumns(minColumn: 300 * ui) { content() }
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .bouncesOnlyWhenNeeded()
        .scrollDismissesKeyboard(.interactively)
        .background(theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// A sub-page whose header and `pinned` view (the box's preview) stay put at the top while the content scrolls
/// under them (owner, 2026-12-08: always see what the box looks like while customizing).
struct BoxPinnedSubpage<Pinned: View, Content: View>: View {
    let title: String
    @ViewBuilder let pinned: () -> Pinned
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var ui

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(backTitle: "Settings", title: title) { dismiss() }
                pinned()
            }
            .padding(.horizontal, theme.margin)
            ScrollView {
                PageColumns(minColumn: 300 * ui) { content() }
                    .padding(.horizontal, theme.margin)
                    .padding(.bottom, 32)
            }
            .bouncesOnlyWhenNeeded()
            .scrollDismissesKeyboard(.interactively)
        }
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
    @Environment(\.uiScale) private var ui
    enum Trailing { case none, chevron, check, external }
    let title: String
    var value: String? = nil
    var trailing: Trailing = .chevron
    var titleColor: Color? = nil

    @Environment(\.theme) private var theme

    var body: some View {
        // Title and value on one line; when both don't fit (setup's "While a song plays · Match the cover"
        // was cut off, owner 2026-12-06) the value goes under the title instead of being truncated.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                titleText.fixedSize()
                Spacer(minLength: 8)
                if let value { valueText(value).fixedSize() }
                trailingMark
            }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    if let value { valueText(value) }
                }
                Spacer(minLength: 8)
                trailingMark
            }
            .padding(.vertical, 8)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(minHeight: 50 * ui)
        .contentShape(Rectangle())
    }

    private var titleText: some View {
        Text(title)
            .themeText(.row)
            .foregroundStyle(titleColor ?? theme.ink)
            .lineLimit(2)
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .themeText(.rowValue)
            .monospacedDigit()
            .foregroundStyle(theme.inkSoft)
            .lineLimit(2)
    }

    @ViewBuilder
    private var trailingMark: some View {
        switch trailing {
            case .none:
                EmptyView()
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: 13 * ui, weight: .semibold))
                    .foregroundStyle(theme.inkSoft)
                    .accessibilityHidden(true)
            case .check:
                Image(systemName: "checkmark")
                    .font(.system(size: 15 * ui, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    .accessibilityHidden(true)
            case .external:
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14 * ui, weight: .medium))
                    .foregroundStyle(theme.inkSoft)
                    .accessibilityHidden(true)
            }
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

extension View {
    /// The pushed page grows out of this view (iOS 18 zoom transition; a plain push before).
    @ViewBuilder
    func zoomSource<ID: Hashable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    /// Pair of `zoomSource`: put on the pushed page.
    @ViewBuilder
    func zoomDestination<ID: Hashable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

/// A text field on a flat panel with a 1 pt outline (Figma: GIPHY key, Client ID).
struct BoxField: View {
    @Environment(\.uiScale) private var ui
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
            .frame(minHeight: 46 * ui)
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
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Light level (0...100 % of the board's safe maximum) to go back to when it is switched on again.
    @AppStorage("statusLightLastPercent") private var lastPercent: Double = 100
    @State private var percent: Double = 100
    /// Which gradient stop the wheel edits.
    @State private var stop = 0
    /// Which song fade colour the wheel edits.
    @State private var songStop = 0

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
                    .frame(minHeight: 54 * ui)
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
                legendRow(Color(hex: 0x00FF00), "Connected")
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
                .frame(width: 14 * ui, height: 14 * ui)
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
        .frame(minHeight: 48 * ui)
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
                .frame(minWidth: 44 * ui, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50 * ui)
    }

    // MARK: During a song

    private var songSection: some View {
        BoxSection(label: "While a song plays") {
            SongLightChooser(bleManager: bleManager, stop: $songStop)
        }
    }

    private var loadingSection: some View {
        BoxSection(label: "While a cover loads") {
            LoadingLightChooser(bleManager: bleManager, stop: $stop)
        }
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

// MARK: - Song details (BLE 1.37)

/// When the title and artist show, as one choice (owner, 2026-12-08: "song details ... more friendlier to use").
/// `always` is the Aa button on Now; the others are the timed words (Settings' old toggle + When).
enum SongDetailsShow: Hashable, CaseIterable {
    case off, start, end, both, always

    var title: String {
        switch self {
        case .off: return "Off"
        case .start: return "Start"
        case .end: return "End"
        case .both: return "Both"
        case .always: return "Always"
        }
    }

    var detail: String {
        switch self {
        case .off: return "Only when you press Aa on Now."
        case .start: return "Fades in once the green light is done, then fades out."
        case .end: return "Fades in just before the song ends."
        case .both: return "At the start and again just before the end."
        case .always: return "Stays up on every song. Same as Aa on Now."
        }
    }
}

/// Settings > Song details: a live preview on top (and the box shows the same words the whole time the page is
/// open: `BLEManager.setSongTextPreview`), then when they show, then how they look as picture tiles: where they
/// sit, their colours, alignment, dim and fade. Timed words need `CAPS:songtext3` (BLE 1.38); Custom, Album cover
/// and Whole screen need `CAPS:songtext2`. Screen colours go as plain sRGB 8-bit (no gamma).
struct SongDetailsPage: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.coverFlight) private var coverFlight
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true

    private var newOK: Bool { bleManager.songText2Usable }

    private var show: SongDetailsShow {
        if bleManager.songTextOn { return .always }
        guard bleManager.songTextFlashOn else { return .off }
        switch bleManager.songTextWhen {
        case .start: return .start
        case .end: return .end
        case .both: return .both
        }
    }

    private func setShow(_ s: SongDetailsShow) {
        switch s {
        case .always:
            bleManager.songTextOn = true
        case .off:
            bleManager.songTextOn = false
            bleManager.songTextFlashOn = false
        case .start, .end, .both:
            bleManager.songTextOn = false
            bleManager.songTextFlashOn = true
            bleManager.songTextWhen = s == .start ? .start : (s == .end ? .end : .both)
        }
    }

    private var showOptions: [SongDetailsShow] {
        bleManager.songTextTimedUsable ? SongDetailsShow.allCases : [.off, .always]
    }

    private var fadeOptions: [(Int, String)] {
        SongTextFade.allCases.map { ($0.rawValue, $0.title) }
    }

    var body: some View {
        BoxPinnedSubpage(title: "Song details", pinned: {
            VStack(spacing: 8) {
                SongDetailsPreview(bleManager: bleManager, boxCover: coverFlight?.front)
                Text(bleManager.isConnected ? "LIVE ON YOUR BOX" : "PREVIEW")
                    .themeText(.eyebrow)
                    .foregroundStyle(bleManager.isConnected ? theme.spotify : theme.inkFaint)
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 2)
            .padding(.bottom, 6)
        }) {
            whenSection
            placeSection
            colourSection
            BoxSection(label: "Align") {
                SongAlignPicker(selection: Binding(get: { bleManager.songTextEffectiveAlign },
                                                   set: { bleManager.songTextAlign = $0 }))
            }
            BoxSection(label: "Font") {
                SongFontPicker(selection: Binding(get: { bleManager.songTextFont },
                                                  set: { bleManager.songTextFont = $0 }))
            }
            // Top and bottom bands dim too (owner, 2026-12-09); 100% is the solid band.
            BoxSection(label: "Dim the cover") {
                StatsPanel {
                    if bleManager.songTextEffectivePlace == .screen {
                        sliderRow(value: Binding(get: { Double(bleManager.songTextDim) },
                                                 set: { bleManager.songTextDim = Int($0.rounded()) }),
                                  range: 30...85, step: 5, label: "Dim the art under the words",
                                  readout: "\(bleManager.songTextDim)%")
                    } else {
                        sliderRow(value: Binding(get: { Double(bleManager.songTextBandDim) },
                                                 set: { bleManager.songTextBandDim = Int($0.rounded()) }),
                                  range: 30...100, step: 5, label: "Dim the art under the band",
                                  readout: bleManager.songTextBandDim >= 100 ? "Solid" : "\(bleManager.songTextBandDim)%")
                    }
                }
            }
            BoxSection(label: "Fade") {
                BoxSegmented(selection: Binding(get: { bleManager.songTextFadeMs },
                                                set: { bleManager.songTextFadeMs = $0 }),
                             options: fadeOptions)
            }
            if !newOK {
                BoxFootnote(text: "Whole screen, Album cover and Custom colours need newer box firmware.")
                    .padding(.top, 12)
            }
        }
        .animation(reduceMotion ? nil : FluidSpring.move, value: bleManager.songTextColourMode)
        .animation(reduceMotion ? nil : FluidSpring.move, value: bleManager.songTextPlace)
        .animation(reduceMotion ? nil : FluidSpring.move, value: show)
        // The box shows the words with these settings while the page is open (owner, 2026-12-08).
        .onAppear { bleManager.setSongTextPreview(true) }
        .onDisappear { bleManager.setSongTextPreview(false) }
    }

    // MARK: When

    private var whenSection: some View {
        BoxSection(label: "When it shows", top: 14) {
            StatsPanel {
                BoxSegmented(selection: Binding(get: { show }, set: { setShow($0) }),
                             options: showOptions.map { ($0, $0.title) })
                    .padding(6)
                Text(show.detail)
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .padding(.top, 2)
                if show == .start || show == .end || show == .both {
                    StatsPanelRule()
                    songTimeline
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    StatsPanelRule()
                    sliderRow(value: Binding(get: { Double(bleManager.songTextFlashSeconds) },
                                             set: { bleManager.songTextFlashSeconds = Int($0.rounded()) }),
                              range: 1...30, step: 1, label: "Seconds the title stays",
                              readout: "\(bleManager.songTextFlashSeconds) s", title: "Stays for")
                }
            }
            if !bleManager.songTextTimedUsable {
                BoxFootnote(text: "Start and End need newer box firmware.")
            }
        }
    }

    // MARK: Place

    private var placeSection: some View {
        let cover = thumbCover
        return BoxSection(label: "Where") {
            HStack(spacing: 8) {
                SongLookTile(title: "Bottom", selected: bleManager.songTextEffectivePlace == .bottom) {
                    placeThumb(.bottom, cover: cover)
                } action: { bleManager.songTextPlace = .bottom }
                SongLookTile(title: "Top", selected: bleManager.songTextEffectivePlace == .top) {
                    placeThumb(.top, cover: cover)
                } action: { bleManager.songTextPlace = .top }
                SongLookTile(title: "Whole screen", selected: bleManager.songTextEffectivePlace == .screen,
                             enabled: newOK) {
                    placeThumb(.screen, cover: cover)
                } action: { bleManager.songTextPlace = .screen }
            }
        }
    }

    /// The cover on the box (the song playing), or a plain gradient with nothing up (owner, 2026-12-09: "instead of
    /// random stock photos of album put the current song").
    private var thumbCover: UIImage? {
        coverFlight?.front ?? bleManager.currentAlbumArt.flatMap { UIImage(data: $0) }
    }

    /// A little copy of the cover with the words' place drawn on it.
    private func placeThumb(_ place: SongTextPlace, cover: UIImage?) -> some View {
        let style = bleManager.songTextStyle(dark: boxDark)
        return GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: place == .top ? .top : .bottom) {
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFill().frame(width: w, height: w).clipped()
                } else {
                    LinearGradient(colors: [Color(hex: 0x6A4BE0), Color(hex: 0x1B1038)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                if place == .screen {
                    Color(hex: style.bg).opacity(Double(style.dim) / 100)
                    VStack(alignment: .leading, spacing: w * 0.05) {
                        Capsule().frame(width: w * 0.6, height: w * 0.09)
                        Capsule().frame(width: w * 0.36, height: w * 0.06)
                    }
                    .foregroundStyle(Color(hex: style.fg))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, w * 0.12)
                } else {
                    ZStack(alignment: .trailing) {
                        Color(hex: style.bg).opacity(Double(bleManager.songTextBandDim) / 100)
                        VStack(alignment: .trailing, spacing: w * 0.04) {
                            Capsule().frame(width: w * 0.5, height: w * 0.08)
                            Capsule().frame(width: w * 0.3, height: w * 0.05)
                        }
                        .foregroundStyle(Color(hex: style.fg))
                        .padding(.trailing, w * 0.1)
                    }
                    .frame(height: w * 0.32)
                }
            }
        }
    }

    // MARK: Colours

    private var colourSection: some View {
        BoxSection(label: "Colours") {
            HStack(spacing: 8) {
                SongLookTile(title: "Automatic", selected: bleManager.songTextEffectiveColourMode == .auto) {
                    swatch(bg: boxDark ? 0x000000 : 0xFFFFFF, fg: boxDark ? 0xFFFFFF : 0x000000)
                } action: { bleManager.songTextColourMode = .auto }
                SongLookTile(title: "From cover", selected: bleManager.songTextEffectiveColourMode == .cover,
                             enabled: newOK) {
                    let c = bleManager.currentCoverColours ?? SongTextCoverColours(bg: 0x2B1D52, fg: 0xFFFFFF)
                    swatch(bg: c.bg, fg: c.fg)
                } action: { bleManager.songTextColourMode = .cover }
                SongLookTile(title: "Your own", selected: bleManager.songTextEffectiveColourMode == .custom,
                             enabled: newOK) {
                    swatch(bg: bleManager.songTextBgHex, fg: bleManager.songTextFgHex)
                } action: { bleManager.songTextColourMode = .custom }
            }
            if bleManager.songTextEffectiveColourMode == .custom {
                VStack(alignment: .leading, spacing: 8) {
                    StatsEyebrow(text: "BACKGROUND")
                        .padding(.top, 8)
                    LightColourPanel(selected: bleManager.songTextBgHex, title: "Background colour",
                                     extras: Self.songPaletteExtras, forScreen: true) { bleManager.songTextBgHex = $0 }
                    StatsEyebrow(text: "TEXT")
                        .padding(.top, 8)
                    LightColourPanel(selected: bleManager.songTextFgHex, title: "Text colour",
                                     extras: Self.songPaletteExtras, forScreen: true) { bleManager.songTextFgHex = $0 }
                }
                .transition(.opacity)
            }
        }
    }

    private func swatch(bg: UInt32, fg: UInt32) -> some View {
        ZStack {
            Color(hex: bg)
            Text("Aa")
                .font(.system(size: 22 * ui, weight: .bold))
                .foregroundStyle(Color(hex: fg))
        }
    }

    // MARK: Pieces

    private func sliderRow(value: Binding<Double>, range: ClosedRange<Double>, step: Double, label: String,
                           readout: String, title: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let title {
                Text(title)
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .fixedSize()
            }
            Slider(value: value, in: range, step: step) { Text(label) }
                .tint(theme.sliderTint)
                .accessibilityValue(readout)
            Text(readout)
                .themeText(.rowValue)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
                .frame(minWidth: 44 * ui, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50 * ui)
    }

    /// Where in the song the words are up.
    private var songTimeline: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.ink)
                    .frame(width: 48)
                    .opacity(show == .end ? 0 : 1)
                Spacer()
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.ink)
                    .frame(width: 48)
                    .opacity(show == .start ? 0 : 1)
            }
            .frame(height: 6)
            .background(RoundedRectangle(cornerRadius: 2).fill(theme.background))
            HStack {
                StatsEyebrow(text: "SONG STARTS")
                Spacer()
                StatsEyebrow(text: "SONG ENDS")
            }
        }
        .accessibilityHidden(true)
    }

    /// Black and grey ahead of the shared palette (a band is usually black or white).
    private static let songPaletteExtras: [UInt32] = [0x000000, 0x808080]
}

/// A choice shown as a picture: a small square drawing over its name, outlined when picked.
private struct SongLookTile<Thumb: View>: View {
    @Environment(\.uiScale) private var ui
    @Environment(\.theme) private var theme
    let title: String
    let selected: Bool
    var enabled = true
    @ViewBuilder let thumb: () -> Thumb
    let action: () -> Void

    var body: some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            VStack(spacing: 8) {
                thumb()
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(theme.rule, lineWidth: 1))
                Text(title)
                    .themeText(.footnote)
                    .foregroundStyle(selected ? theme.ink : theme.inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                .stroke(selected ? theme.ink : Color.clear, lineWidth: 2))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .disabled(!enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(enabled ? "" : "Needs newer box firmware")
    }
}

/// Left / middle / right / justified as the usual text-alignment icons.
private struct SongAlignPicker: View {
    @Environment(\.uiScale) private var ui
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: SongTextAlign
    @Namespace private var slot

    private let options: [(SongTextAlign, String, String)] = [
        (.left, "text.alignleft", "Left"), (.middle, "text.aligncenter", "Middle"),
        (.right, "text.alignright", "Right"), (.justified, "text.justify", "Poster"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let (value, icon, name) = options[i]
                let on = value == selection
                Button {
                    withAnimation(reduceMotion ? nil : FluidSpring.snap) { selection = value }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon).font(.system(size: 16 * ui, weight: .medium))
                        Text(name).themeText(.footnote)
                    }
                    .foregroundStyle(on ? theme.ink : theme.inkFaint)
                    .frame(maxWidth: .infinity, minHeight: 52 * ui)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(theme.background)
                                .matchedGeometryEffect(id: "slot", in: slot)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }
}

/// One chip per typeface, each showing "Aa" in that face; scrolls sideways (eight do not fit across a phone).
private struct SongFontPicker: View {
    @Environment(\.uiScale) private var ui
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: SongTextFont
    @Namespace private var slot

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(SongTextFont.allCases, id: \.self) { value in
                        let on = value == selection
                        Button {
                            withAnimation(reduceMotion ? nil : FluidSpring.snap) { selection = value }
                        } label: {
                            VStack(spacing: 3) {
                                Text("Aa").font(Font(value.font(20 * ui, bold: true) as CTFont))
                                Text(value.title).themeText(.footnote)
                            }
                            .foregroundStyle(on ? theme.ink : theme.inkFaint)
                            .frame(minWidth: 72 * ui, minHeight: 52 * ui)
                            .background {
                                if on {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(theme.background)
                                        .matchedGeometryEffect(id: "slot", in: slot)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(value)
                        .accessibilityLabel("\(value.title) font")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(3)
            }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }
}

/// The top of Song details: a square with the current song's cover (a "Midnight City / M83" gradient when nothing
/// is playing) and the words drawn by the same `SongTextMirror` the player uses, from the settings being edited.
/// Always shown while the page is open, even with Aa off; it follows every change and every song change with the
/// same ease-in-out fade the box uses.
private struct SongDetailsPreview: View {
    @ObservedObject var bleManager: BLEManager
    /// The picture the box shows right now (kept until the box starts drawing the next one), so a song skipped
    /// while this page is open plays the box's transition here too (owner, 2026-12-09).
    var boxCover: UIImage? = nil
    @AppStorage(ThemeID.darkStorageKey) private var boxDark = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: UIImage?
    @State private var coverColours: SongTextCoverColours?
    @State private var coverID = 0
    @State private var layout: SongTextLayout?

    private static let sampleNames: (title: String, artist: String) = ("Midnight City", "M83")
    private static let sampleColours = SongTextCoverColours(bg: 0x2B1D52, fg: 0xFFFFFF)

    private var names: (title: String, artist: String) { bleManager.currentSongNames ?? Self.sampleNames }

    private var style: SongTextStyle {
        bleManager.songTextStyle(dark: boxDark, cover: cover == nil ? Self.sampleColours : coverColours)
    }

    /// Everything the layout depends on, so it is laid out again only when one of them changes.
    private var layoutKey: String {
        "\(names.title)|\(names.artist)|\(style.place.rawValue)|\(bleManager.songTextEffectiveAlign.rawValue)|\(bleManager.songTextFont.rawValue)"
    }

    private var fade: Animation? {
        reduceMotion ? nil : .timingCurve(0.33, 1, 0.68, 1, duration: Double(bleManager.songTextFadeMs) / 1000)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, 220)
            ZStack {
                coverLayer(side: side)
                if let layout {
                    SongTextMirror(layout: layout, look: .band, style: style, side: side)
                        .id(layout.mask.hashValue)
                        .transition(.opacity)
                }
            }
            .frame(width: side, height: side)
            .clipped()
            .frame(maxWidth: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 220)
        .frame(maxWidth: .infinity)
        .animation(fade, value: layout?.mask.hashValue)
        .animation(fade, value: coverID)
        .task(id: layoutKey) {
            layout = SongTextRenderer.make(title: names.title, artist: names.artist,
                                           screen: style.place == .screen, align: bleManager.songTextEffectiveAlign,
                                           font: bleManager.songTextFont)
        }
        .task(id: bleManager.currentAlbumArt) {
            let art = bleManager.currentAlbumArt
            let image = art.flatMap { UIImage(data: $0) }
            cover = image
            coverColours = image.flatMap { SongTextCoverColour.colours(from: $0) }
            coverID &+= 1
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the song words over the cover")
    }

    @ViewBuilder
    private func coverLayer(side: CGFloat) -> some View {
        if let shown = boxCover ?? cover {
            ArtStage(image: shown, side: side, label: "Cover on your box", value: "",
                     event: bleManager.transitionEvent)
        } else {
            plainCover(side: side)
        }
    }

    @ViewBuilder
    private func plainCover(side: CGFloat) -> some View {
        Group {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(hex: 0x6A4BE0), Color(hex: 0x1B1038)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .id(coverID)
        .transition(.opacity)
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
    @Environment(\.uiScale) private var ui
    @ObservedObject var spotifyManager: SpotifyManager
    @Environment(\.theme) private var theme
    @AppStorage(GiphyClient.keyDefaultsKey) private var giphyKey = ""
    @AppStorage(Onboarding.doneKey) private var onboardingDone = true
    @State private var clientID = ""
    @State private var savedNote: String?
    @State private var confirmDemo = false
    @State private var confirmRestore = false
    private var demoBackup: Bool { AppReset.hasDemoBackup }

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
            BoxSection(label: "Setup") {
                StatsPanel {
                    // Shows first-launch setup again (ContentView swaps to it when the flag clears).
                    BoxButtonRow(row: BoxRow(title: "Set up the box again")) { onboardingDone = false }
                }
                BoxFootnote(text: "Runs the first-launch steps again. Your saved covers stay.")
            }
            BoxSection(label: "Demo (testing only)") {
                StatsPanel {
                    BoxButtonRow(row: BoxRow(title: "Start a demo", trailing: .none)) { confirmDemo = true }
                    if demoBackup {
                        StatsPanelRule()
                        BoxButtonRow(row: BoxRow(title: "Restore my settings", trailing: .none)) { confirmRestore = true }
                    }
                }
                BoxFootnote(text: demoBackup
                            ? "A demo is running. Restore puts your own settings and files back."
                            : "Starts over at setup for someone new. Spotify and GIPHY stay connected; your settings are backed up first.")
            }
            .alert("Start a demo?", isPresented: $confirmDemo) {
                Button("Cancel", role: .cancel) {}
                Button("Start") { AppReset.startDemo() }
            } message: {
                Text("Your settings and files are backed up, then the app closes. Open it again to set up from the start. Spotify and GIPHY stay connected.")
            }
            .alert("Restore your settings?", isPresented: $confirmRestore) {
                Button("Cancel", role: .cancel) {}
                Button("Restore", role: .destructive) { AppReset.restoreMine() }
            } message: {
                Text("This replaces what is set up now with your own settings and files, then closes the app.")
            }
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
                .frame(minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }
}

// MARK: - Saved on your box (Figma 13)

/// Covers, photos and GIFs (from the owner's videos) saved on the box's card, newest first, from the
/// phone's own record (`ShownCovers`): the board reports only how many it keeps, not which.
struct SavedOnBoxPage: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @ObservedObject private var store = ShownCovers.shared
    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var show: Filter = .all
    /// The tile tapped: its file card grows out of the tile (owner, 2026-12-05: not a swipe-up sheet).
    @State private var selected: ShownCovers.Entry?
    @Namespace private var zoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    /// Same soft spring as the Settings move, so it feels like the rest of the app.
    private var zoomMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.88)
    }

    private func open(_ entry: ShownCovers.Entry?) {
        withAnimation(zoomMotion) { selected = entry }
    }

    var body: some View {
        ZStack {
            page
            if selected != nil {
                SavedItemDeck(entries: filtered, selected: $selected, zoom: zoom,
                              thumbnail: { store.thumbnail(for: $0) },
                              onMove: { id in gridScroll?.scrollTo(id, anchor: .center) },
                              onClose: { open(nil) })
                    .zIndex(1)
            }
        }
    }

    /// Scrolls the grid behind the deck to the card on top, so closing flies the picture back to its tile.
    @State private var gridScroll: ScrollViewProxy?

    private var page: some View {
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
                ScrollViewReader { proxy in
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(filtered) { entry in
                            Button { open(entry) } label: { cell(entry) }
                                .buttonStyle(ThemedPressStyle())
                                .accessibilityHint("Shows its details; swipe to go through the rest")
                                .disabled(selected != nil)
                                .id(entry.id)
                        }
                    }
                    .onAppear { gridScroll = proxy }
                }
                .padding(.top, 14)
                // Redraw cells when a thumbnail lands.
                .id(store.thumbsVersion)
            }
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
                        .frame(maxWidth: .infinity, minHeight: 36 * ui)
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
                .font(.system(size: 15 * ui, weight: .medium))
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
                        .frame(width: 32 * ui, height: 32 * ui)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46 * ui)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    private func cell(_ entry: ShownCovers.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    // While its card is open the picture lives in the card; the tile keeps its place.
                    if selected?.id != entry.id {
                        SavedThumb(image: store.thumbnail(for: entry.id))
                            .matchedGeometryEffect(id: entry.id, in: zoom)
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

/// A saved picture, square, cropped to fill (the grid tile and the card share it, so it can fly between them).
struct SavedThumb: View {
    let image: UIImage?
    @Environment(\.theme) private var theme

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    theme.artSurface
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
    }
}

/// Every saved item as a stack of file cards you swipe through (owner, 2026-12-05: "swipe through all of
/// them somewhat similar to the transition selector but you can see info about every one"). Left goes to
/// the next, right back to the one before; the card follows the finger with a little tilt and the
/// neighbour shows underneath. The first card grows out of its tile; closing puts the picture back into
/// the tile of whichever card is on top (the grid scrolls to it underneath).
struct SavedItemDeck: View {
    @Environment(\.uiScale) private var ui
    let entries: [ShownCovers.Entry]
    @Binding var selected: ShownCovers.Entry?
    let zoom: Namespace.ID
    let thumbnail: (String) -> UIImage?
    let onMove: (String) -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: CGFloat = 0
    /// The top card flying off: -1 left (to the next), +1 right (to the one before).
    @State private var flying: CGFloat = 0
    /// The card first opened is the only one whose words rise in; later cards arrive whole.
    @State private var firstID: String?
    /// The opening zoom is over: coming back to the first card later doesn't replay its rise.
    @State private var settled = false

    private let threshold: CGFloat = 90

    private var index: Int {
        guard let id = selected?.id else { return 0 }
        return entries.firstIndex { $0.id == id } ?? 0
    }

    var body: some View {
        ZStack {
            theme.background.opacity(0.94)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { if flying == 0 { onClose() } }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, theme.margin)
                Spacer(minLength: 8)
                if let current = selected {
                    stack(current)
                        .padding(.horizontal, theme.margin)
                }
                Spacer(minLength: 12)
                arrows
                    .padding(.bottom, 16)
            }
        }
        .onAppear {
            guard firstID == nil else { return }
            firstID = selected?.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled = true }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
    }

    // MARK: Top bar

    /// "3 OF 48" in the middle like the transition deck, the close square on the right.
    private var topBar: some View {
        ZStack {
            Text("\(index + 1) of \(entries.count)")
                .themeText(.eyebrow)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13 * ui, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .frame(width: 34 * ui, height: 34 * ui)
                        .background(RoundedRectangle(cornerRadius: 3).fill(theme.artSurface))
                        .frame(width: 44 * ui, height: 44 * ui)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(.top, 6)
    }

    // MARK: Cards

    /// The way the top card is going: negative shows the next one underneath, positive the one before.
    private var lean: CGFloat { drag + flying * threshold }

    private func neighbour(_ step: Int) -> ShownCovers.Entry? {
        let i = index + step
        return entries.indices.contains(i) ? entries[i] : nil
    }

    private func stack(_ current: ShownCovers.Entry) -> some View {
        let under = lean < 0 ? neighbour(1) : (lean > 0 ? neighbour(-1) : nil)
        let pull = min(1, abs(lean) / threshold)
        return ZStack {
            if let under {
                SavedItemCard(entry: under, image: thumbnail(under.id), zoom: nil, risesIn: false)
                    .scaleEffect(0.94 + 0.06 * pull)
                    .opacity(0.5 + 0.5 * pull)
                    .accessibilityHidden(true)
            }
            SavedItemCard(entry: current, image: thumbnail(current.id), zoom: zoom,
                          risesIn: !settled && current.id == firstID)
                .offset(x: drag + flying * 600)
                .rotationEffect(.degrees(Double(drag + flying * 600) / 26), anchor: .bottom)
                .gesture(swipe)
                .accessibilityAction(named: "Next") { go(1) }
                .accessibilityAction(named: "Previous") { go(-1) }
        }
        .id(current.id)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard flying == 0 else { return }
                var x = value.translation.width
                // Rubber band at either end of the list.
                if (x < 0 && neighbour(1) == nil) || (x > 0 && neighbour(-1) == nil) { x /= 4 }
                drag = x
            }
            .onEnded { value in
                let projected = value.predictedEndTranslation.width
                if (value.translation.width < -threshold || projected < -threshold * 2.5), neighbour(1) != nil {
                    go(1)
                } else if (value.translation.width > threshold || projected > threshold * 2.5), neighbour(-1) != nil {
                    go(-1)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { drag = 0 }
                }
            }
    }

    /// Fly the top card off (left for the next, right for the one before), then the one underneath is on top.
    private func go(_ step: Int) {
        guard flying == 0, let target = neighbour(step) else { return }
        let land = {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                flying = 0
                drag = 0
                selected = target
            }
            onMove(target.id)
        }
        if reduceMotion { land(); return }
        withAnimation(.easeIn(duration: 0.2)) { flying = step > 0 ? -1 : 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: land)
    }

    // MARK: Buttons

    private var arrows: some View {
        HStack(spacing: 40) {
            arrow("chevron.left", label: "Previous", enabled: neighbour(-1) != nil) { go(-1) }
            Text("Swipe")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .accessibilityHidden(true)
            arrow("chevron.right", label: "Next", enabled: neighbour(1) != nil) { go(1) }
        }
    }

    private func arrow(_ system: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17 * ui, weight: .semibold))
                .foregroundStyle(theme.ink)
                .frame(width: 52 * ui, height: 52 * ui)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(theme.inkSoft, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(label)
    }
}

/// One saved cover, photo or GIF as a card laid out like a file's info (owner, 2026-12-05: "make it look
/// more like a file", plain dates like 12/6/27 11:32pm, no transition). Things recorded before this page
/// existed show a dash.
struct SavedItemCard: View {
    @Environment(\.uiScale) private var ui
    let entry: ShownCovers.Entry
    let image: UIImage?
    /// Set on the top card: its picture is the one that flies to and from the grid.
    let zoom: Namespace.ID?
    /// The words rise in after the picture (the first card only).
    var risesIn = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                picture
                    .frame(width: 112 * ui, height: 112 * ui)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kindLabel)
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.inkFaint)
                    Text(entry.title)
                        .themeText(.sheetTitle)
                        .foregroundStyle(theme.ink)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .themeText(.footnote)
                            .foregroundStyle(theme.inkSoft)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CardPart(on: risesIn, delay: 0.1))
            }
            info
                .padding(.top, 14)
                .modifier(CardPart(on: risesIn, delay: 0.14))
            if entry.cacheKey == nil {
                Text("The key and path are recorded from the next time it shows on your box.")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .modifier(CardPart(on: risesIn, delay: 0.14))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(theme.artSurface)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
                .modifier(CardPart(on: risesIn, delay: 0.04))
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var picture: some View {
        if let zoom {
            SavedThumb(image: image).matchedGeometryEffect(id: entry.id, in: zoom)
        } else {
            SavedThumb(image: image)
        }
    }

    /// Finder's Get Info, in the app's mono: label left, value right, a rule between rows.
    private var info: some View {
        VStack(spacing: 0) {
            field("Kind", kindName)
            rule
            field("Created", entry.firstShown.map(Self.stamp) ?? "\u{2014}")
            rule
            field("Last shown", Self.stamp(entry.lastShown))
            rule
            field("Times shown", entry.timesShown.map { $0.formatted() } ?? "\u{2014}")
            rule
            field("Last load", lastLoad)
            rule
            field("Size", size)
            rule
            field("Key", entry.cacheKey ?? "\u{2014}", long: true)
            rule
            field("Path", entry.cardPath ?? "\u{2014}", long: true)
        }
    }

    private var rule: some View {
        Rectangle().fill(theme.rule).frame(height: 1)
    }

    private var kindLabel: String {
        switch entry.resolvedKind {
        case .song: return "SONG COVER"
        case .photo: return "PHOTO"
        case .gif: return "GIF"
        }
    }

    private var kindName: String {
        switch entry.resolvedKind {
        case .song: return "Song cover"
        case .photo: return "Photo"
        case .gif: return "GIF"
        }
    }

    private var subtitle: String {
        [entry.artist, entry.album ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// "From card · 0.3 s" or "Sent new · 1.8 s".
    private var lastLoad: String {
        guard let fromCard = entry.lastFromCard else { return "\u{2014}" }
        var parts = [fromCard ? "From card" : "Sent new"]
        if let ms = entry.lastMs { parts.append(String(format: "%.1f s", Double(ms) / 1000)) }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// Bytes over the air the last time it was sent new.
    private var size: String {
        guard let bytes = entry.lastBytes, bytes > 0 else { return "\u{2014}" }
        return "\(max(1, bytes / 1024)) KB"
    }

    private static let stampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d/yy h:mma"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f
    }()

    /// "12/6/27 11:32pm": a plain date and time, like a file's.
    static func stamp(_ date: Date) -> String { stampFormat.string(from: date) }

    private func field(_ label: String, _ value: String, long: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased())
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkSoft)
                .frame(width: 88 * ui, alignment: .leading)
            Text(value)
                .themeText(.mono)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.leading)
                .lineLimit(long ? 3 : 1)
                .minimumScaleFactor(long ? 0.8 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 7)
    }
}

/// The card's words and panel come in just after the picture starts to grow, rising a little.
private struct CardPart: ViewModifier {
    let on: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(!on || shown ? 1 : 0)
            .offset(y: !on || shown || reduceMotion ? 0 : 10)
            .onAppear {
                guard on else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.28).delay(delay)) { shown = true }
            }
    }
}

// MARK: - Clear covers (Figma 18)

/// The bottom sheet that confirms clearing the box's card: a red warning square, the count, what is
/// lost, a red Clear and a Cancel.
struct ClearCoversSheet: View {
    @Environment(\.uiScale) private var ui
    let count: Int?
    let onClear: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                .stroke(theme.destructive, lineWidth: 1.5)
                .frame(width: 44 * ui, height: 44 * ui)
                .overlay(Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 20 * ui, weight: .medium))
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
                    .frame(maxWidth: .infinity, minHeight: 52 * ui)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.destructive))
            }
            .buttonStyle(ThemedPressStyle())
            Button { dismiss() } label: {
                Text("Cancel")
                    .themeText(.button)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 52 * ui)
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
