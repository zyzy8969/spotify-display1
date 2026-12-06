import SwiftUI

// Small pieces of the Figma "Now" screen used by `NowPlayingScreen` (NowPlayingView.swift).

/// The mono status line under the box: a small coloured square (status colour), the text, an optional
/// figure on the right.
struct NowStatusLine: View {
    let text: String
    let color: Color
    let trailing: String?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text.uppercased())
                .themeText(.mono)
                .foregroundStyle(theme.inkSoft)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing.uppercased())
                    .themeText(.mono)
                    .foregroundStyle(theme.inkFaint)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A square chip: "✦ Pixel dissolve ›".
struct NowChip: View {
    let symbol: String
    let text: String
    let hint: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(text)
                    .themeText(.row)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkFaint)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityHint(hint)
    }
}

/// The small brightness control the "☼ 70%" chip opens.
struct BrightnessSheet: View {
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var value: Double = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Brightness")
                    .themeText(.sheetTitle)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(Int((value / 255 * 100).rounded()))%")
                    .themeText(.rowValue)
                    .foregroundStyle(theme.inkSoft)
                    .monospacedDigit()
            }
            HStack(spacing: 12) {
                Image(systemName: "sun.min")
                    .foregroundStyle(theme.inkFaint)
                Slider(value: $value, in: 10...255, step: 1)
                    .tint(theme.sliderTint)
                    .accessibilityLabel("Brightness")
                    .accessibilityValue("\(Int((value / 255 * 100).rounded())) percent")
                Image(systemName: "sun.max")
                    .foregroundStyle(theme.inkFaint)
            }
            Button { dismiss() } label: {
                Text("Done")
                    .themeText(.button)
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            }
            .buttonStyle(ThemedPressStyle())
        }
        .padding(.horizontal, theme.margin)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.background.ignoresSafeArea())
        .onAppear { value = max(10, Double(bleManager.brightness)) }
        .onChange(of: value) { newValue in
            bleManager.setBrightness(UInt8(min(255, max(0, newValue))))
        }
    }
}

// MARK: - The box's own screens in the app (Figma "0 · Intro", owner 2026-12-05)

/// Which of the box's own screens it shows right now (firmware `showWaitingScreen` / `showReadyScreen`).
enum BoxScreenKind: Equatable {
    /// Not connected: "open the app", Bluetooth searching, the logo square flashing blue.
    case searching
    /// Connected, nothing played yet: "play something", the logo square green.
    case ready
}

/// The box's waiting and ready screens, drawn the way the firmware draws them (main.cpp `boxStatusScreen`:
/// a 42 px mark at y 61, the title's box at y 125, the mono line's at y 160, on a 240 x 240 panel), so the
/// cover spot shows exactly what the box shows. Day / night follows the app, like the box's screens.
struct BoxScreenMirror: View {
    let kind: BoxScreenKind
    let side: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var night: Bool { theme.colorScheme == .dark }
    private var bg: Color { night ? Color(hex: 0x0E0E0C) : .white }
    private var fg: Color { night ? .white : Color(hex: 0x111111) }
    private var sub: Color { night ? Color(hex: 0x8C897F) : Color(hex: 0x6B6B6B) }
    private static let blue = Color(hex: 0x0A84FF)
    private static let green = Color(hex: 0x3DDC84)

    private var title: String { kind == .searching ? "open the app" : "play something" }
    private var line: String { kind == .searching ? "BLUETOOTH · SEARCHING" : "CONNECTED · ON SPOTIFY" }

    var body: some View {
        ZStack(alignment: .top) {
            bg
            mark
                .padding(.top, 61)
            Text(title)
                .font(.custom(BrandFonts.display, fixedSize: 18).weight(.bold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .padding(.top, 125)
            Text(line)
                .font(.custom(BrandFonts.mono, fixedSize: 10))
                .tracking(0.8)
                .foregroundStyle(sub)
                .lineLimit(1)
                .padding(.top, 160)
        }
        .frame(width: 240, height: 240)
        .scaleEffect(side / 240, anchor: .topLeading)
        .frame(width: side, height: side, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .searching
            ? "Your box's screen: open the app, Bluetooth searching"
            : "Your box's screen: play something, connected")
    }

    /// The logo mark: a hollow square (9 % stroke) and a small square (24 %) low right inside it.
    private var mark: some View {
        let s: CGFloat = 42
        let inner = (s * 0.24).rounded()
        let at = (s * 0.545).rounded()
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(fg, lineWidth: (s * 0.09).rounded())
            innerSquare(inner)
                .offset(x: at, y: at)
        }
        .frame(width: s, height: s)
    }

    @ViewBuilder
    private func innerSquare(_ side: CGFloat) -> some View {
        if kind == .searching && !reduceMotion {
            // The box's searching flash: half a second on, half off.
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let on = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                Rectangle().fill(on ? Self.blue : bg).frame(width: side, height: side)
            }
        } else {
            Rectangle().fill(kind == .searching ? Self.blue : Self.green).frame(width: side, height: side)
        }
    }
}

/// Three thin square rings going out from the box while it is being looked for, about once a second
/// (Figma "00b Looking for your box").
struct PulseRings: View {
    let side: CGFloat
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            EmptyView()
        } else {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                ZStack {
                    ForEach(0 ..< 3, id: \.self) { i in
                        // Each ring takes 1.5 s to go out 22 pt and fade; they start half a second apart.
                        let p = (t / 1.5 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                        let grow = CGFloat(p) * 22
                        RoundedRectangle(cornerRadius: 6 + grow / 2)
                            .stroke(color, lineWidth: 1.5)
                            .frame(width: side + grow * 2, height: side + grow * 2)
                            .opacity(0.55 * (1 - p))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Opens the Spotify app (owner, 2026-12-05: "through the app you should be able to start spotify").
/// Opening a URL scheme needs no Info.plist entry (only `canOpenURL` does); without the app, Spotify's
/// web player opens instead.
enum SpotifyApp {
    @MainActor
    static func open() {
        guard let app = URL(string: "spotify:") else { return }
        UIApplication.shared.open(app) { opened in
            if !opened, let web = URL(string: "https://open.spotify.com") {
                UIApplication.shared.open(web)
            }
        }
    }
}

/// Full-width "Open Spotify" button, shown in place of the controls while nothing plays.
struct OpenSpotifyButton: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Button { SpotifyApp.open() } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                Text("Open Spotify")
                    .themeText(.button)
            }
            .foregroundStyle(theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityHint("Opens Spotify so you can pick something to play")
    }
}

/// Launch intro (Figma "00a Launch"): the box's logo with its inner square running through the rainbow,
/// as the box does at power-on, then it fades into the app. Every launch, about 1.6 s; shorter once the
/// box is already found. Reduce Motion: no colour cycle, just the fade.
struct LaunchIntro: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            TimelineView(.animation(paused: reduceMotion)) { context in
                let hue = (context.date.timeIntervalSince(start) / 2.5).truncatingRemainder(dividingBy: 1)
                let colour = reduceMotion ? theme.ink : Color(hue: hue, saturation: 0.85, brightness: 1)
                VStack(spacing: 26) {
                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(colour)
                            .frame(width: 60, height: 60)
                            .blur(radius: 36)
                            .opacity(reduceMotion ? 0 : 0.55)
                            .offset(x: 14, y: 14)
                        Rectangle().strokeBorder(theme.ink, lineWidth: 8)
                            .frame(width: 88, height: 88)
                        Rectangle().fill(colour)
                            .frame(width: 21, height: 21)
                            .offset(x: 48, y: 48)
                    }
                    .frame(width: 88, height: 88)
                    Text("the box")
                        .font(.custom(BrandFonts.display, fixedSize: 36).weight(.bold))
                        .foregroundStyle(theme.ink)
                }
            }
            VStack {
                Spacer()
                Text("LOOKING FOR YOUR BOX")
                    .font(.custom(BrandFonts.mono, fixedSize: 11))
                    .tracking(1.2)
                    .foregroundStyle(theme.inkSoft)
                    .padding(.bottom, 28)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("the box. Looking for your box")
    }
}
