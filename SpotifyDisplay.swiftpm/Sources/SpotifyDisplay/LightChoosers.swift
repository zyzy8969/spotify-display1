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
        .accessibilityHint(detail)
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
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 84 * ui, alignment: .topLeading)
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
    /// In a palette grid: as wide as its column (square), so the grid fills the panel evenly.
    var fill = false
    @Environment(\.theme) private var theme
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color(hex: hex))
            .modifier(SquareSize(fill: fill, side: 40 * ui))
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
    var fill = false
    /// Set: one tap opens / closes the wheel inside the panel instead of a sheet (owner, 2026-12-09: "i have to
    /// hold it ... that menu pops up and it dims the top which provides an inaccurate color").
    var inlineOpen: Binding<Bool>? = nil
    let set: (UInt32) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false

    private var custom: Bool { !LightPalette.isSwatch(hex) }
    private var showing: Bool { inlineOpen?.wrappedValue ?? false }

    var body: some View {
        Button {
            if let inlineOpen {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { inlineOpen.wrappedValue.toggle() }
            } else {
                open = true
            }
        } label: {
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
            .modifier(SquareSize(fill: fill, side: 40 * ui))
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(custom || showing ? theme.ink : theme.rule,
                                                              lineWidth: custom || showing ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel("Any colour")
        .accessibilityHint(showing ? "Closes the colour wheel" : "Opens the colour wheel")
        .accessibilityAddTraits(custom ? .isSelected : [])
        .sheet(isPresented: $open) {
            LEDColourWheelSheet(title: title, initialHex: hex, onChange: set)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}

/// Fixed side, or (in a grid) as wide as the column and square.
private struct SquareSize: ViewModifier {
    let fill: Bool
    let side: CGFloat
    func body(content: Content) -> some View {
        if fill { content.frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit) }
        else { content.frame(width: side, height: side) }
    }
}

/// THE colour picker, used by every colour menu in the app: the preset squares (`extras` first, e.g. black and
/// grey for song text), then the wheel square. The squares share the panel's width evenly: 6 to a row when the
/// cells fill whole rows of 6 (12 = black, grey, 9 colours, wheel), otherwise 5 (10 = 9 colours + wheel).
struct LightPaletteGrid: View {
    let selected: UInt32?
    let wheelHex: UInt32
    let wheelTitle: String
    var extras: [UInt32] = []
    var inlineOpen: Binding<Bool>? = nil
    let set: (UInt32) -> Void

    private var cells: [UInt32] { extras + LightPalette.swatches.map { $0.hex }.filter { !extras.contains($0) } }
    private var columns: Int { (cells.count + 1) % 6 == 0 ? 6 : 5 }

    private func name(_ hex: UInt32) -> String {
        LightPalette.swatches.first { $0.hex == hex }?.name
            ?? (hex == 0x000000 ? "Black" : (hex == 0x808080 ? "Grey" : String(format: "Colour %06X", hex)))
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
            ForEach(cells, id: \.self) { hex in
                Button { set(hex) } label: {
                    LightSquare(hex: hex, selected: hex == selected, fill: true)
                }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel(name(hex))
                .accessibilityAddTraits(hex == selected ? .isSelected : [])
            }
            LightWheelSquare(hex: wheelHex, title: wheelTitle, fill: true, inlineOpen: inlineOpen, set: set)
        }
    }
}

/// One colour in its grey panel: the shared picker.
struct LightColourPanel: View {
    let selected: UInt32
    var title = "Any colour"
    var extras: [UInt32] = []
    /// Screen colours (song text): a brightness slider under the wheel, as the box's screen shows dark colours.
    var forScreen = false
    let set: (UInt32) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var ui
    @State private var wheelOpen = false

    var body: some View {
        VStack(spacing: 14) {
            LightPaletteGrid(selected: selected, wheelHex: selected, wheelTitle: title, extras: extras,
                             inlineOpen: $wheelOpen, set: set)
            if wheelOpen {
                VStack(spacing: 12) {
                    LEDColourWheelInline(hex: selected, side: 190 * ui, keepValue: forScreen, onChange: set)
                    if forScreen {
                        HStack(spacing: 10) {
                            Image(systemName: "sun.min").foregroundStyle(theme.inkSoft).accessibilityHidden(true)
                            Slider(value: Binding(get: { Self.brightness(selected) },
                                                  set: { set(Self.withBrightness(selected, $0)) }), in: 0.05...1)
                                .tint(theme.sliderTint)
                                .accessibilityLabel("Brightness")
                            Image(systemName: "sun.max").foregroundStyle(theme.inkSoft).accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }

    static func brightness(_ hex: UInt32) -> Double {
        Double(max(hex >> 16 & 0xFF, hex >> 8 & 0xFF, hex & 0xFF)) / 255
    }

    static func withBrightness(_ hex: UInt32, _ v: Double) -> UInt32 {
        let (h, s) = LEDColourWheelSheet.hueSaturation(hex)
        return AlbumLightColour.hsvToHex(h: h, s: s, v: v)
    }
}

/// Fade: the chosen colours as squares (the one being edited is outlined), + to add one, presets and the
/// wheel change the outlined one, Remove drops it. Used for the loading fade and the song fade.
struct LightFadePanel: View {
    @Environment(\.uiScale) private var ui
    let hexes: [UInt32]
    @Binding var stop: Int
    let noun: String
    let set: ([UInt32]) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.lightCompact) private var compact

    private var current: Int { min(stop, max(0, hexes.count - 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
            LightPaletteGrid(selected: hexes.indices.contains(current) ? hexes[current] : nil,
                             wheelHex: hexes.isEmpty ? 0xFF0000 : hexes[current],
                             wheelTitle: "Fade colour \(current + 1)") { replace($0) }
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
    let set: (RainbowSpeed) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BoxSegmented(selection: Binding(get: { speed }, set: set),
                         options: RainbowSpeed.allCases.map { ($0, $0.title) })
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
            EmptyView()  // the card's own swatch already shows the colour
        case .colour:
            LightColourPanel(selected: bleManager.songLightHex) { bleManager.setSongLightColour($0) }
        case .fade:
            LightFadePanel(hexes: bleManager.songFadeHexes, stop: $stop, noun: "fade colour") {
                bleManager.setSongFade($0)
            }
        case .rainbow:
            RainbowSpeedPanel(speed: bleManager.songRainbowSpeed) {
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
            LightFadePanel(hexes: bleManager.gradientHexes, stop: $stop, noun: "fade colour") {
                bleManager.setGradient($0)
            }
        case .rainbow:
            RainbowSpeedPanel(speed: bleManager.loadingRainbowSpeed) {
                bleManager.setLoadingRainbowSpeed($0)
            }
        case .none:
            EmptyView()
        }
    }
}
