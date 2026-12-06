import SwiftUI

// The status light's choices as cards (Figma 26 / 27, owner 2026-12-06: "the same menu" for while a song
// plays and while a cover loads), with the picked card's options under it. Used by Settings › Light and by
// onboarding, so both look and behave the same.

/// Setup's light steps use short cards and no panel headings, so a step fits above Continue without
/// scrolling (owner, 2026-12-06). Settings keeps the full cards.
private struct LightCompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var lightCompact: Bool {
        get { self[LightCompactKey.self] }
        set { self[LightCompactKey.self] = newValue }
    }
}

/// One choice: a small swatch, a name and a line under it. Selected = outlined, with a check.
/// Compact: swatch and name on one line, no line under it.
struct LightCard<Swatch: View>: View {
    @Environment(\.uiScale) private var ui
    let title: String
    let detail: String
    let selected: Bool
    @ViewBuilder let swatch: () -> Swatch
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lightCompact) private var compact

    var body: some View {
        Button(action: action) {
            Group { if compact { short } else { tall } }
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                .fill(selected ? theme.rule : theme.artSurface))
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                .stroke(selected ? theme.ink : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(compact ? detail : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var check: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 14 * ui, weight: .semibold))
            .foregroundStyle(theme.ink)
            .transition(.opacity.combined(with: .scale(scale: 0.7)))
    }

    private var short: some View {
        HStack(spacing: 10) {
            swatch()
                .frame(width: 24 * ui, height: 24 * ui)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            if selected { check }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 52 * ui)
    }

    private var tall: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                swatch()
                    .frame(width: 32 * ui, height: 32 * ui)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                Spacer(minLength: 4)
                if selected { check }
            }
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 10)
            Text(detail)
                .themeText(.footnote)
                .foregroundStyle(theme.inkFaint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 104 * ui, alignment: .topLeading)
    }
}

/// Swatch fills for the cards.
enum LightSwatch {
    static func one(_ hex: UInt32) -> some View { Color(hex: hex) }

    static func fade(_ hexes: [UInt32]) -> some View {
        LinearGradient(colors: (hexes.count > 1 ? hexes : hexes + hexes).map { Color(hex: $0) },
                       startPoint: .leading, endPoint: .trailing)
    }

    static var rainbow: some View {
        LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 0.85, brightness: 1) },
                       startPoint: .leading, endPoint: .trailing)
    }

    static func cover(_ hex: UInt32) -> some View {
        ZStack(alignment: .topLeading) {
            Color(hex: hex)
            Color.white.opacity(0.35).frame(width: 13, height: 13).padding(5)
        }
    }

    struct Off: View {
        @Environment(\.theme) private var theme
        var body: some View {
            RoundedRectangle(cornerRadius: 3)
                .stroke(theme.rule, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
        }
    }
}

/// A two-column grid of cards.
struct LightCardGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            content()
        }
    }
}

/// A palette square; the picked one is outlined.
struct LightSquare: View {
    @Environment(\.uiScale) private var ui
    let hex: UInt32
    let selected: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color(hex: hex))
            .frame(width: 40 * ui, height: 40 * ui)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(selected ? theme.ink : theme.rule,
                                                              lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
    }
}

/// The last palette square: a small colour wheel. Tapping it pops up the full wheel for any other colour
/// (owner, 2026-12-06: "color selector should be one of the squares then it popups"). Outlined, with the
/// picked colour in its middle, while the colour is not one of the presets.
struct LightWheelSquare: View {
    @Environment(\.uiScale) private var ui
    let hex: UInt32
    let title: String
    let set: (UInt32) -> Void
    @Environment(\.theme) private var theme
    @State private var open = false

    private var custom: Bool { !LightPalette.isSwatch(hex) }

    var body: some View {
        Button { open = true } label: {
            ZStack {
                AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6)
                                    .map { Color(hue: $0, saturation: 1, brightness: 1) },
                                center: .center)
                RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: 20)
                if custom {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(hex: hex))
                        .frame(width: 16 * ui, height: 16 * ui)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5))
                }
            }
            .frame(width: 40 * ui, height: 40 * ui)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(custom ? theme.ink : theme.rule,
                                                              lineWidth: custom ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel("Any colour")
        .accessibilityHint("Opens the colour wheel")
        .accessibilityAddTraits(custom ? .isSelected : [])
        .sheet(isPresented: $open) {
            LEDColourWheelSheet(title: title, initialHex: hex, onChange: set)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}

/// The presets and the wheel square, five to a row (two rows).
struct LightPaletteGrid: View {
    let selected: UInt32?
    let wheelHex: UInt32
    let wheelTitle: String
    let set: (UInt32) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 10), count: 5),
                  alignment: .leading, spacing: 10) {
            ForEach(LightPalette.swatches, id: \.hex) { swatch in
                Button { set(swatch.hex) } label: {
                    LightSquare(hex: swatch.hex, selected: swatch.hex == selected)
                }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(swatch.hex == selected ? .isSelected : [])
            }
            LightWheelSquare(hex: wheelHex, title: wheelTitle, set: set)
        }
    }
}

/// One colour: the preset squares; the last square opens the colour wheel for any other colour.
struct LightColourPanel: View {
    let selected: UInt32
    let set: (UInt32) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LightPaletteGrid(selected: selected, wheelHex: selected, wheelTitle: "Any colour", set: set)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }
}

/// Fade: the chosen colours as squares (the one being edited is outlined), + to add one, presets and the
/// wheel change the outlined one, Remove drops it. Used for the loading fade and the song fade.
struct LightFadePanel: View {
    @Environment(\.uiScale) private var ui
    let hexes: [UInt32]
    @Binding var stop: Int
    let noun: String
    let note: String
    let set: ([UInt32]) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lightCompact) private var compact

    private var current: Int { min(stop, max(0, hexes.count - 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !compact { StatsEyebrow(text: "YOUR COLOURS \u{00B7} \(hexes.count) OF \(LoadingColour.gradientMax)") }
            HStack(spacing: 10) {
                ForEach(hexes.indices, id: \.self) { i in
                    Button { stop = i } label: {
                        LightSquare(hex: hexes[i], selected: i == current)
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("\(noun.prefix(1).uppercased() + noun.dropFirst()) \(i + 1)")
                    .accessibilityAddTraits(i == current ? .isSelected : [])
                }
                if hexes.count < LoadingColour.gradientMax {
                    Button {
                        let last = hexes.last ?? 0xFF0000
                        let i = LightPalette.swatches.firstIndex { $0.hex == last } ?? -1
                        let next = LightPalette.swatches[(i + 1) % LightPalette.swatches.count].hex
                        set(hexes + [next])
                        stop = hexes.count
                    } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(theme.rule, lineWidth: 1)
                            .frame(width: 40 * ui, height: 40 * ui)
                            .overlay(Image(systemName: "plus")
                                .font(.system(size: 15 * ui, weight: .medium))
                                .foregroundStyle(theme.ink))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("Add a \(noun)")
                }
                Spacer(minLength: 0)
                if hexes.count > 1 {
                    Button {
                        var list = hexes
                        list.remove(at: current)
                        set(list)
                        stop = max(0, current - 1)
                    } label: {
                        Text("Remove")
                            .themeText(.rowValue)
                            .foregroundStyle(theme.destructive)
                            .frame(minWidth: 44 * ui, minHeight: 44 * ui)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("Remove \(noun) \(current + 1)")
                }
            }
            if !compact { StatsEyebrow(text: "CHANGE THE OUTLINED ONE") }
            LightPaletteGrid(selected: hexes.indices.contains(current) ? hexes[current] : nil,
                             wheelHex: hexes.isEmpty ? 0xFF0000 : hexes[current],
                             wheelTitle: "Fade colour \(current + 1)") { replace($0) }
            BoxFootnote(text: note)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    private func replace(_ hex: UInt32) {
        var list = hexes
        guard current < list.count else { return }
        list[current] = hex
        set(list)
    }
}

/// Slow / Normal / Fast for a rainbow.
struct RainbowSpeedPanel: View {
    let speed: RainbowSpeed
    let note: String
    let set: (RainbowSpeed) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StatsEyebrow(text: "SPEED")
            BoxSegmented(selection: Binding(get: { speed }, set: set),
                         options: RainbowSpeed.allCases.map { ($0, $0.title) })
            BoxFootnote(text: note)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }
}

/// While a song plays: Match the cover / One colour / Fade / Rainbow / Off, then the picked one's options.
struct SongLightChooser: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @Binding var stop: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LightCardGrid {
                LightCard(title: "Match the cover", detail: "Changes with every song", selected: mode == .album,
                          swatch: { LightSwatch.cover(bleManager.albumLightHex) }) { bleManager.setSongLight(.album) }
                LightCard(title: "One colour", detail: "Always the same", selected: mode == .colour,
                          swatch: { LightSwatch.one(bleManager.songLightHex) }) {
                    bleManager.setSongLightColour(bleManager.songLightHex)
                }
                LightCard(title: "Fade", detail: "Between colours you pick", selected: mode == .fade,
                          swatch: { LightSwatch.fade(bleManager.songFadeHexes) }) {
                    bleManager.setSongFade(bleManager.songFadeHexes)
                }
                LightCard(title: "Rainbow", detail: "Turns through every colour", selected: mode == .rainbow,
                          swatch: { LightSwatch.rainbow }) { bleManager.setSongLight(.rainbow) }
            }
            LightCard(title: "Off", detail: "Dark while a song plays", selected: mode == .off,
                      swatch: { LightSwatch.Off() }) { bleManager.setSongLight(.off) }
            options
                .padding(.top, 2)
                .transition(.opacity.combined(with: .offset(y: -6)))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: mode)
    }

    private var mode: SongLight { bleManager.songLight }

    @ViewBuilder
    private var options: some View {
        switch mode {
        case .album:
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: bleManager.albumLightHex))
                    .frame(width: 14 * ui, height: 14 * ui)
                    .accessibilityHidden(true)
                BoxFootnote(text: "Now: picked from the cover on your box. Black-and-white covers get white.")
            }
        case .colour:
            LightColourPanel(selected: bleManager.songLightHex) { bleManager.setSongLightColour($0) }
        case .fade:
            LightFadePanel(hexes: bleManager.songFadeHexes, stop: $stop, noun: "fade colour",
                           note: "The light fades from each colour to the next while a song plays, 3 s per colour.") {
                bleManager.setSongFade($0)
            }
        case .rainbow:
            RainbowSpeedPanel(speed: bleManager.songRainbowSpeed,
                              note: "One turn through every colour every \(Int(bleManager.songRainbowSpeed.songSeconds)) s.") {
                bleManager.setSongRainbowSpeed($0)
            }
        case .off:
            EmptyView()
        }
    }
}

/// While a cover loads: One colour / Fade / Rainbow / None, then the picked one's options.
struct LoadingLightChooser: View {
    @ObservedObject var bleManager: BLEManager
    @Binding var stop: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Pick: Hashable { case one, fade, rainbow, none }

    private var pick: Pick {
        switch bleManager.loadingColour {
        case .gradient: return .fade
        case .rainbow: return .rainbow
        case .none: return .none
        default: return .one
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LightCardGrid {
                LightCard(title: "One colour", detail: "Pulses while it loads", selected: pick == .one,
                          swatch: { LightSwatch.one(bleManager.customLoadingHex) }) {
                    bleManager.setCustomLoadingColour(bleManager.customLoadingHex)
                }
                LightCard(title: "Fade", detail: "Between colours you pick", selected: pick == .fade,
                          swatch: { LightSwatch.fade(bleManager.gradientHexes) }) {
                    bleManager.setGradient(bleManager.gradientHexes)
                }
                LightCard(title: "Rainbow", detail: "Turns through every colour", selected: pick == .rainbow,
                          swatch: { LightSwatch.rainbow }) { bleManager.setLoadingColour(.rainbow) }
                LightCard(title: "None", detail: "No light while it loads", selected: pick == .none,
                          swatch: { LightSwatch.Off() }) { bleManager.setLoadingColour(.none) }
            }
            options
                .padding(.top, 2)
                .transition(.opacity.combined(with: .offset(y: -6)))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: pick)
    }

    @ViewBuilder
    private var options: some View {
        switch pick {
        case .one:
            LightColourPanel(selected: bleManager.customLoadingHex) { bleManager.setCustomLoadingColour($0) }
        case .fade:
            LightFadePanel(hexes: bleManager.gradientHexes, stop: $stop, noun: "fade colour",
                           note: "The light fades from each colour to the next while a cover loads, 1 s per colour.") {
                bleManager.setGradient($0)
            }
        case .rainbow:
            RainbowSpeedPanel(speed: bleManager.loadingRainbowSpeed,
                              note: String(format: "One turn through every colour every %.1f s.",
                                           bleManager.loadingRainbowSpeed.loadingSeconds)) {
                bleManager.setLoadingRainbowSpeed($0)
            }
        case .none:
            BoxFootnote(text: "No light while a cover loads. The green \u{201C}done\u{201D} still shows.")
        }
    }
}
