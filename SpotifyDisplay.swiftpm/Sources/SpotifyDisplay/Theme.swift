import SwiftUI

// MARK: - Theme identity

/// The one look: "the box" (2026-12-04 redesign, Figma M8eYwdD1G5j8ZTuXVkwyKW). Crayon, Quiet and
/// Keyring were removed; any stored value lands here. Day or night is the only choice
/// (`darkKey`, switched from the main screen's header or Settings).
enum ThemeID: String, CaseIterable, Identifiable {
    case box

    static let storageKey = "uiTheme"
    static let fallback: ThemeID = .box

    var id: String { rawValue }

    /// Every stored value (old theme names included) is the box.
    static func from(_ raw: String) -> ThemeID { .box }

    /// Where the night switch is stored.
    var darkKey: String { Self.darkStorageKey }
    static let darkStorageKey = "uiDark.box"
    /// Night is the box's original look.
    var defaultDark: Bool { true }

    var theme: Theme { theme(dark: defaultDark) }

    func theme(dark: Bool) -> Theme { dark ? .boxNight : .boxDay }
}

/// How a theme moves. The cover itself always plays the board's own transition (`ArtStage`); this is
/// everything around it: the title and artist when the song changes, and buttons when pressed.
/// Reduce Motion: every style becomes a plain crossfade and presses only dim.
enum ThemeMotion {
    /// Crayon: things pop in with a little overshoot and tilt, like a sticker slapped on a page.
    case bouncy
    /// Quiet: nothing moves; words blur into focus and buttons only dim.
    case soft
    /// Keyring: mechanical, like a flip display: new words roll up from below, buttons click down.
    case ticker
}

/// Colours of the drawn keychain around the cover (Keyring).
struct Housing {
    /// The keychain's case.
    var body: Color
    /// Thin edge highlight, so the case reads on a page of nearly the same darkness.
    var edge: Color
    /// The metal key ring and its link. Decorative.
    var ring: Color
}

/// How the Stats screen draws the per-phase timing breakdown.
enum StatsStyle {
    /// Thick hand-drawn bars, one colour per phase (Crayon).
    case crayonBars
    /// Thin flat bars on a dim track (Quiet).
    case thinBars
    /// No bars: dotted leaders between name and value, slowest step in the accent (Serif).
    case dotLeaders
}

/// What the album-art slot shows before any cover has arrived.
enum PlaceholderStyle {
    case scribbles
    case filledRings
    case hairlineRings
}

// MARK: - Tokens

/// Every colour, metric and style switch a screen needs. Screens read this from the
/// environment (`@Environment(\.theme)`) and never branch on the theme name for colour.
///
/// Contrast (WCAG 2.x, against `background`): every *text* token is at least 4.5:1, every
/// state-carrying *mark* token (`ringOff`, `toggleOff`, `fresh`, `display`, `spotify`) at
/// least 3:1. Tokens documented as decorative (`rule`, `artPalette`, `doodle`) carry no meaning.
struct Theme {
    var id: ThemeID
    var colorScheme: ColorScheme

    // Surfaces
    var background: Color = .white
    var artSurface: Color = .white

    // Text
    var ink: Color = .black
    var inkSoft: Color = .gray
    var inkFaint: Color = .gray
    var headerLink: Color = .black
    var backTint: Color = .black

    // Marks with meaning
    var control: Color = .black
    var controlStrong: Color = .black
    var spotify: Color = .green
    var display: Color = .blue
    var fresh: Color = .orange
    var accent: Color = .red
    var destructive: Color = .red
    var ringOff: Color = .gray
    var toggleOff: Color = .gray
    var toggleOnFill: Color = .black
    var toggleOnKnob: Color = .white
    var sliderTint: Color = .black
    var primaryFill: Color = .black
    var onPrimary: Color = .white

    /// Per-phase colours for `.crayonBars` / `.thinBars`: lookup, download, convert, send, other.
    var phaseColors: [Color] = [.black]

    // Decorative only
    var rule: Color = .gray
    var artPalette: [Color] = [.gray]
    var doodle: [Color] = [.gray]
    var artFrame: Color? = nil

    // Shape and metrics
    /// Crayon wobble strength. 0 draws crisp geometry; 1 is the Crayon look.
    var wobble: CGFloat = 0
    var iconStroke: CGFloat = 1.4
    var stripThickness: CGFloat = 2
    var artCornerRadius: CGFloat = 6
    var artShadowColor: Color = .clear
    var artShadowRadius: CGFloat = 0
    var artShadowY: CGFloat = 0
    var artBorder: Color? = nil
    var buttonCornerRadius: CGFloat = 27
    var doodleWidthScale: CGFloat = 1
    var margin: CGFloat = 22

    var statsStyle: StatsStyle = .thinBars
    var placeholder: PlaceholderStyle = .filledRings
    /// Stats hero: Serif puts its small-caps "Last transfer" label above the big number.
    var heroLabelAbove: Bool = false

    // Signature (what makes each theme its own, beyond colour)
    var motion: ThemeMotion = .soft
    /// Crayon: the big cover sits a little crooked, like a photo stuck on by hand (degrees).
    var artTilt: Double = 0
    /// Quiet: a soft, blurred glow of the current cover behind the top of the screen.
    var ambientArt: Bool = false
    /// Keyring: the cover sits in a drawing of the keychain. nil draws the bare cover.
    var housing: Housing? = nil

    var isWobbly: Bool { wobble > 0 }

    /// Safe palette lookup for decorative colour lists.
    static func pick(_ palette: [Color], _ index: Int) -> Color {
        guard !palette.isEmpty else { return .gray }
        return palette[index % palette.count]
    }
}

// MARK: - The box

extension Theme {
    /// Night: near-black page, white words. Black and white only; colour means status
    /// (blue = Bluetooth, red = a problem, green = on). Hard corners. Contrast vs #0E0E0C.
    static let boxNight: Theme = {
        var t = Theme(id: .box, colorScheme: .dark)
        t.background = Color(hex: 0x0E0E0C)
        t.artSurface = Color(hex: 0x1A1A17)
        t.ink = Color(hex: 0xFFFFFF)            // 19.4:1
        t.inkSoft = Color(hex: 0xA9A59B)        // 8.0:1
        t.inkFaint = Color(hex: 0x8C897F)       // 5.6:1
        t.headerLink = Color(hex: 0xFFFFFF)
        t.backTint = Color(hex: 0xFFFFFF)
        t.control = Color(hex: 0xFFFFFF)
        t.controlStrong = Color(hex: 0xFFFFFF)
        t.spotify = Color(hex: 0x3DDC84)        // green = on / connected (Figma, same as the box)
        t.display = Color(hex: 0x0A84FF)        // blue = Bluetooth / the box
        t.fresh = Color(hex: 0xFFFFFF)
        t.accent = Color(hex: 0xFFFFFF)
        t.destructive = Color(hex: 0xFF3B30)    // red = a problem
        t.ringOff = Color(hex: 0x8C897F)
        t.toggleOff = Color(hex: 0x4A4842)
        t.toggleOnFill = Color(hex: 0x34C759)
        t.toggleOnKnob = Color(hex: 0xFFFFFF)
        t.sliderTint = Color(hex: 0xFFFFFF)
        t.primaryFill = Color(hex: 0xFFFFFF)
        t.onPrimary = Color(hex: 0x0E0E0C)
        t.phaseColors = [
            Color(hex: 0xFFFFFF), Color(hex: 0x34C759), Color(hex: 0xA9A59B),
            Color(hex: 0x0A84FF), Color(hex: 0x4A4842)
        ]
        t.rule = Color(hex: 0x2E2E29)
        t.artPalette = [
            Color(hex: 0x1A1A17), Color(hex: 0x24241F), Color(hex: 0x4A4842),
            Color(hex: 0x8C897F), Color(hex: 0xFFFFFF)
        ]
        t.doodle = [
            Color(hex: 0x4A4842), Color(hex: 0xFFFFFF), Color(hex: 0x8C897F),
            Color(hex: 0x0A84FF), Color(hex: 0x4A4842), Color(hex: 0x34C759)
        ]
        t.wobble = 0
        t.iconStroke = 1.8
        t.stripThickness = 3
        t.artCornerRadius = 2
        t.artShadowColor = Color(hex: 0x000000, opacity: 0.55)
        t.artShadowRadius = 20
        t.artShadowY = 16
        t.buttonCornerRadius = 3
        t.doodleWidthScale = 0.6
        t.margin = 20
        t.statsStyle = .thinBars
        t.placeholder = .hairlineRings
        t.motion = .soft
        // The cover sits in the mini box, like Keyring did (owner, 2026-12-04). The case is black by day too.
        t.housing = Housing(body: Color(hex: 0x1C1B19), edge: Color(hex: 0x3A3833), ring: Color(hex: 0x9A968C))
        return t
    }()

    /// Day: pure white page (no cream), near-black words. Contrast vs #FFFFFF.
    static let boxDay: Theme = {
        var t = Theme.boxNight
        t.colorScheme = .light
        t.background = Color(hex: 0xFFFFFF)
        t.artSurface = Color(hex: 0xF2F2F2)
        t.ink = Color(hex: 0x111111)            // 18.9:1
        t.inkSoft = Color(hex: 0x555555)        // 7.5:1
        t.inkFaint = Color(hex: 0x6B6B6B)       // 5.3:1
        t.headerLink = Color(hex: 0x111111)
        t.backTint = Color(hex: 0x111111)
        t.control = Color(hex: 0x111111)
        t.controlStrong = Color(hex: 0x111111)
        t.spotify = Color(hex: 0x1F9E57)
        t.display = Color(hex: 0x0A6CDB)        // 4.9:1
        t.fresh = Color(hex: 0x111111)
        t.accent = Color(hex: 0x111111)
        t.destructive = Color(hex: 0xD70015)    // 5.6:1
        t.ringOff = Color(hex: 0x6B6B6B)
        t.toggleOff = Color(hex: 0xC8C8C8)
        t.toggleOnFill = Color(hex: 0x1F9E4A)
        t.toggleOnKnob = Color(hex: 0xFFFFFF)
        t.sliderTint = Color(hex: 0x111111)
        t.primaryFill = Color(hex: 0x111111)
        t.onPrimary = Color(hex: 0xFFFFFF)
        t.phaseColors = [
            Color(hex: 0x111111), Color(hex: 0x1F9E4A), Color(hex: 0x6B6B6B),
            Color(hex: 0x0A6CDB), Color(hex: 0xC8C8C8)
        ]
        t.rule = Color(hex: 0xE0E0E0)
        t.artPalette = [
            Color(hex: 0xF2F2F2), Color(hex: 0xE8E8E8), Color(hex: 0xC8C8C8),
            Color(hex: 0x6B6B6B), Color(hex: 0x111111)
        ]
        t.doodle = [
            Color(hex: 0xC8C8C8), Color(hex: 0x111111), Color(hex: 0x6B6B6B),
            Color(hex: 0x0A6CDB), Color(hex: 0xC8C8C8), Color(hex: 0x1F9E4A)
        ]
        t.artShadowColor = Color(hex: 0x000000, opacity: 0.16)
        t.artShadowRadius = 18
        t.artShadowY = 12
        t.housing = Housing(body: Color(hex: 0x141414), edge: Color(hex: 0x141414), ring: Color(hex: 0x8C8C8C))
        return t
    }()
}

// MARK: - Environment

private struct ThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: Theme = .boxNight
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeEnvironmentKey.self] }
        set { self[ThemeEnvironmentKey.self] = newValue }
    }
}

// MARK: - Helpers

extension Color {
    /// `0xRRGGBB` in sRGB.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
