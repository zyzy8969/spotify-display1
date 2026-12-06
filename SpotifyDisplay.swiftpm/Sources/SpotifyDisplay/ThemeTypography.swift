import SwiftUI
import UIKit
import CoreText

/// What a piece of text *is*. Each theme maps a role to its own face, size and case.
enum TextRole {
    case trackTitle
    case trackArtist
    case statusLabel
    case headerLink
    case footer
    case footnote
    case row
    case rowValue
    case button
    case heading
    case lead
    case sheetTitle
    /// A group's heading inside a sheet (Settings): one clear step above `.row`, below `.sheetTitle`.
    case sectionTitle
    case statBig
    case statUnit
    case eyebrow
    case phaseName
    case phaseValue
    case statNumber
    case statCaption
    /// Debug/live detail. Always system monospaced, scaled from `.caption2`.
    case mono
}

enum FontFace {
    case light, regular, semibold, bold, italic
}

enum FontFamily {
    case chalkboard, system
    /// The box: Space Grotesk titles, Geist words, Geist Mono labels (bundled, OFL).
    case brand
}

struct TextSpec {
    var size: CGFloat
    /// Dynamic Type anchor: the text scales with this style.
    var style: Font.TextStyle
    var face: FontFace = .regular
    var tracking: CGFloat = 0
    var uppercase: Bool = false
    /// System family only: SF Mono instead of SF Pro (Keyring's tag-style status and number labels).
    var monospaced: Bool = false
    /// Brand family only: a title in Space Grotesk.
    var display: Bool = false
}

/// Registers the bundled brand fonts once at launch. A font that is missing falls back to the
/// system face (Font.custom does that on its own), so a packaging slip never breaks the app.
enum BrandFonts {
    static let display = "Space Grotesk"
    static let text = "Geist"
    static let mono = "Geist Mono"

    static func register() {
        for name in ["SpaceGrotesk", "Geist", "GeistMono", "ComicNeue-Bold", "Anton-Regular"] {
            let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            guard let url else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension ThemeID {
    var fontFamily: FontFamily { .brand }

    func textSpec(_ role: TextRole) -> TextSpec { Self.boxSpec(role) }

    /// Words people read in the sans; short status and number labels in mono caps, like the
    /// box's device readouts ("CONNECTED", "0.3 S"). Sizes from the 393x852 Figma frames.
    private static func boxSpec(_ role: TextRole) -> TextSpec {
        switch role {
        case .trackTitle: return TextSpec(size: 28, style: .title, face: .bold, display: true)
        case .trackArtist: return TextSpec(size: 15, style: .subheadline)
        case .statusLabel: return TextSpec(size: 11, style: .caption2, tracking: 0.8, uppercase: true, monospaced: true)
        case .headerLink: return TextSpec(size: 15, style: .subheadline)
        case .footer: return TextSpec(size: 12, style: .caption, tracking: 0.8, uppercase: true, monospaced: true)
        case .footnote: return TextSpec(size: 13, style: .footnote)
        case .row: return TextSpec(size: 17, style: .body)
        case .rowValue: return TextSpec(size: 15, style: .subheadline)
        case .button: return TextSpec(size: 17, style: .headline, face: .semibold)
        case .heading: return TextSpec(size: 34, style: .largeTitle, face: .bold, display: true)
        case .lead: return TextSpec(size: 15, style: .subheadline)
        case .sheetTitle: return TextSpec(size: 20, style: .title3, face: .semibold, display: true)
        case .sectionTitle: return TextSpec(size: 19, style: .title3, face: .semibold, display: true)
        case .statBig: return TextSpec(size: 60, style: .largeTitle, face: .semibold, monospaced: true)
        case .statUnit: return TextSpec(size: 12, style: .caption, tracking: 0.8, uppercase: true, monospaced: true)
        case .eyebrow: return TextSpec(size: 11, style: .caption2, tracking: 0.8, uppercase: true, monospaced: true)
        case .phaseName: return TextSpec(size: 13, style: .footnote)
        case .phaseValue: return TextSpec(size: 13, style: .footnote, monospaced: true)
        case .statNumber: return TextSpec(size: 26, style: .title, face: .semibold, monospaced: true)
        case .statCaption: return TextSpec(size: 11, style: .caption2, tracking: 0.8, uppercase: true, monospaced: true)
        case .mono: return TextSpec(size: 11, style: .caption2)
        }
    }
}

// MARK: - Font construction

enum ThemeFonts {
    static func font(
        for spec: TextSpec,
        family: FontFamily,
        boldText: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) -> Font {
        switch family {
        case .chalkboard:
            // Chalkboard SE ships with iOS in Light, Regular and Bold (no italic).
            let name: String
            switch spec.face {
            case .bold, .semibold:
                name = "ChalkboardSE-Bold"
            case .light:
                name = boldText ? "ChalkboardSE-Regular" : "ChalkboardSE-Light"
            case .regular, .italic:
                name = boldText ? "ChalkboardSE-Bold" : "ChalkboardSE-Regular"
            }
            return .custom(name, size: spec.size, relativeTo: spec.style)

        case .brand:
            let size = scaledSize(spec.size, style: spec.style, dynamicTypeSize: dynamicTypeSize)
            let family = spec.monospaced ? BrandFonts.mono : (spec.display ? BrandFonts.display : BrandFonts.text)
            return .custom(family, fixedSize: size).weight(weight(spec.face, boldText: boldText))

        case .system:
            // `Font.system(size:)` does not scale on its own, so scale the artboard size
            // through UIFontMetrics for the current Dynamic Type setting.
            let size = scaledSize(spec.size, style: spec.style, dynamicTypeSize: dynamicTypeSize)
            let weight: Font.Weight
            switch spec.face {
            case .light: weight = boldText ? .regular : .light
            case .regular, .italic: weight = boldText ? .semibold : .regular
            case .semibold: weight = boldText ? .bold : .semibold
            case .bold: weight = boldText ? .heavy : .bold
            }
            let base = Font.system(size: size, weight: weight, design: spec.monospaced ? .monospaced : .default)
            return spec.face == .italic ? base.italic() : base
        }
    }

    private static func weight(_ face: FontFace, boldText: Bool) -> Font.Weight {
        switch face {
        case .light: return boldText ? .regular : .light
        case .regular, .italic: return boldText ? .semibold : .regular
        case .semibold: return boldText ? .bold : .semibold
        case .bold: return boldText ? .heavy : .bold
        }
    }

    static func scaledSize(_ size: CGFloat, style: Font.TextStyle, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: contentSizeCategory(for: dynamicTypeSize))
        return UIFontMetrics(forTextStyle: uiTextStyle(for: style)).scaledValue(for: size, compatibleWith: traits)
    }

    private static func uiTextStyle(for style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .body: return .body
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        @unknown default: return .body
        }
    }

    private static func contentSizeCategory(for size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}

// MARK: - Compact scale

/// Multiplies every themed text size below it (1 = artboard sizes). Nerd mode sets it below 1 so the
/// Now Playing column and the stats under it fit together. Dynamic Type still scales on top of it.
private struct ThemeTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var themeTextScale: CGFloat {
        get { self[ThemeTextScaleKey.self] }
        set { self[ThemeTextScaleKey.self] = newValue }
    }
}

// MARK: - Screen size scale

/// Sizes the whole UI up on bigger screens (owner, 2026-12-06: "icons and everything should be sized up"
/// on the big phones, iPad and Mac). 1 on phones up to 6.3" (the artboard), 1.08 on Plus / Pro Max and a
/// closed foldable, 1.2 on iPad, Mac and an open foldable; never more than the height allows (700 pt
/// tall = 1), so a short window is not crowded. ContentView sets it from the window size; themed text,
/// the margins, the header and the playback controls multiply by it. Dynamic Type still scales on top.
enum UIScale {
    static func factor(for size: CGSize) -> CGFloat {
        let byWidth: CGFloat = size.width > 500 ? 1.2 : (size.width > 410 ? 1.08 : 1)
        let byHeight = max(1, size.height / 700)
        return min(byWidth, byHeight)
    }
}

private struct UIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

// MARK: - Modifier

/// Applies the current theme's face, size, tracking and case for `role`.
/// Honours Dynamic Type (via `relativeTo:` / UIFontMetrics) and the Bold Text setting.
struct ThemeTextModifier: ViewModifier {
    let role: TextRole
    @Environment(\.theme) private var theme
    @Environment(\.themeTextScale) private var textScale
    @Environment(\.uiScale) private var uiScale
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        var spec = theme.id.textSpec(role)
        if textScale != 1 {
            // Compact (nerd mode) sizes: never below 11pt, or below the role's own size if smaller.
            spec.size = max(min(spec.size, 11), (spec.size * textScale).rounded())
        }
        if uiScale != 1 { spec.size = (spec.size * uiScale).rounded() }
        let font: Font = role == .mono
            ? .system(.caption2, design: .monospaced)
            : ThemeFonts.font(
                for: spec,
                family: theme.id.fontFamily,
                boldText: legibilityWeight == .bold,
                dynamicTypeSize: dynamicTypeSize
            )
        return content
            .font(font)
            .tracking(spec.tracking)
            .textCase(spec.uppercase ? .uppercase : nil)
    }
}

extension View {
    func themeText(_ role: TextRole) -> some View {
        modifier(ThemeTextModifier(role: role))
    }
}
