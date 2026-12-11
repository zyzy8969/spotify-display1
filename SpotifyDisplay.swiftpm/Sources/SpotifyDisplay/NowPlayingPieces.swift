import SwiftUI

// Small pieces of the Figma "Now" screen used by `NowPlayingScreen` (NowPlayingView.swift).

/// The mono status line under the box: the text in its status colour, an optional figure on the right.
struct NowStatusLine: View {
    let text: String
    let color: Color
    let trailing: String?
    /// The LED is on its slow rainbow: the words turn through the hues with it.
    var rainbow = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Owner's Figma (2026-12-05): no square in front; the words themselves take the LED's colour.
        HStack(spacing: 8) {
            Group {
                if rainbow && !reduceMotion {
                    TimelineView(.periodic(from: .now, by: 1.0 / 15)) { context in
                        let turn = (context.date.timeIntervalSinceReferenceDate / 8).truncatingRemainder(dividingBy: 1)
                        words.foregroundStyle(Color(hue: turn, saturation: 1, brightness: 1))
                    }
                } else {
                    words.foregroundStyle(rainbow ? Color(hue: 0.6, saturation: 1, brightness: 1) : color)
                        .animation(.easeInOut(duration: 0.6), value: color)
                }
            }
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

    private var words: some View {
        Text(text.uppercased()).themeText(.mono)
    }
}

/// A square chip: "✦ Pixel dissolve ›".
struct NowChip: View {
    @Environment(\.uiScale) private var ui
    let symbol: String
    let text: String
    let hint: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12 * ui, weight: .semibold))
                Text(text)
                    .themeText(.row)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10 * ui, weight: .semibold))
                    .foregroundStyle(theme.inkFaint)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 36 * ui)
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityHint(hint)
    }
}

/// The small brightness control the "☼ 70%" chip opens.
struct BrightnessSheet: View {
    @Environment(\.uiScale) private var ui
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
                    .frame(maxWidth: .infinity, minHeight: 48 * ui)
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
    /// Power-on and connecting: the logo and "the box" (main.cpp `showBootScreen`), until the board draws
    /// the first cover of this connection.
    case boot
    /// Not connected: the app can't see the box, so it may be unplugged or out of range. Its screen is shown
    /// dark (owner, 2026-12-06: unplugged, "that screen should be black"), not the searching screen.
    case off
    /// A firmware update coming in (main.cpp `showUpdatingScreen`): "updating", "KEEP IT PLUGGED IN", the square
    /// flashing orange and the percentage under it, so the app shows what the box shows (owner, 2026-12-10).
    case updating(Int)
}

/// The box's waiting and ready screens, drawn the way the firmware draws them (main.cpp `boxStatusScreen`:
/// a 60 px mark at y 46, the title's box at y 122, the mono line's at y 168, on a 240 x 240 panel), so the
/// cover spot shows exactly what the box shows. Day / night follows the app, like the box's screens.
struct BoxScreenMirror: View {
    let kind: BoxScreenKind
    let side: CGFloat
    /// Day / night for an off-screen render (`frame565`); nil = follow the app's theme.
    var nightOverride: Bool? = nil
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var night: Bool { nightOverride ?? (theme.colorScheme == .dark) }

    /// The box's own screen as the panel's frame (240 x 240, RGB565 little-endian), for the old frame of the
    /// transition the board draws from that screen into the first cover (`BLEManager.handleTransitionStart`).
    @MainActor
    static func frame565(kind: BoxScreenKind, night: Bool) -> Data? {
        let renderer = ImageRenderer(content: BoxScreenMirror(kind: kind, side: 240, nightOverride: night))
        renderer.scale = 1
        guard let cg = renderer.cgImage else { return nil }
        let w = 240, h = 240
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = Data(count: w * h * 2)
        out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            for i in 0..<(w * h) {
                let r = UInt16(rgba[i * 4]), g = UInt16(rgba[i * 4 + 1]), b = UInt16(rgba[i * 4 + 2])
                let v = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
                dst[i * 2] = UInt8(v & 0xFF)
                dst[i * 2 + 1] = UInt8(v >> 8)
            }
        }
        return out
    }
    private var bg: Color { night ? Color(hex: 0x0E0E0C) : .white }
    private var fg: Color { night ? .white : Color(hex: 0x111111) }
    // Night: white like the board (owner, 2026-12-06: "no grey"); day keeps the grey.
    private var sub: Color { night ? Color(hex: 0xFFFFFF) : Color(hex: 0x6B6B6B) }
    private static let blue = Color(hex: 0x0A84FF)
    private static let green = Color(hex: 0x3DDC84)
    private static let orange = Color(hex: 0xFF8C00)  // main.cpp BOX_ORANGE

    private var title: String {
        switch kind {
        case .searching: return "open the app"
        case .updating: return "updating"
        default: return "play something"
        }
    }
    private var line: String {
        switch kind {
        case .searching: return "BLUETOOTH · SEARCHING"
        case .updating: return "KEEP IT PLUGGED IN"
        default: return "CONNECTED · ON SPOTIFY"
        }
    }
    private var flashes: Bool {
        if case .updating = kind { return true }
        return kind == .searching
    }
    private var markColour: Color {
        if case .updating = kind { return Self.orange }
        return kind == .searching ? Self.blue : Self.green
    }

    var body: some View {
        Group {
            switch kind {
            case .boot: bootScreen
            case .off: Color.black
            case .searching, .ready, .updating: statusScreen
            }
        }
        .frame(width: 240, height: 240)
        .scaleEffect(side / 240, anchor: .topLeading)
        .frame(width: side, height: side, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .off ? "Your box isn't connected"
            : kind == .searching ? "Your box's screen: open the app, Bluetooth searching"
            : kind == .ready ? "Your box's screen: play something, connected"
            : kind == .boot ? "Your box's screen: the box, connecting" : "Your box is updating, \(updatePct) percent")
    }

    /// main.cpp: a 54 px mark at y 76 (inner square in the ink colour) and "the box" (22 px) at y 145.
    private var bootScreen: some View {
        ZStack(alignment: .top) {
            bg
            logo(54, inner: fg)
                .padding(.top, 76)
            Text("the box")
                .font(.custom(BrandFonts.display, fixedSize: 22).weight(.bold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .padding(.top, 145)
        }
    }

    private func logo(_ s: CGFloat, inner: Color) -> some View {
        let i = (s * 0.24).rounded()
        let at = (s * 0.545).rounded()
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(fg, lineWidth: (s * 0.09).rounded())
            Rectangle().fill(inner).frame(width: i, height: i)
                .offset(x: at, y: at)
        }
        .frame(width: s, height: s)
    }

    private var statusScreen: some View {
        ZStack(alignment: .top) {
            bg
            mark
                .padding(.top, 46)
            Text(title)
                .font(.custom(BrandFonts.display, fixedSize: 25).weight(.bold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .padding(.top, 122)
            Text(line)
                .font(.custom(BrandFonts.mono, fixedSize: 12))
                .tracking(1.0)
                .foregroundStyle(sub)
                .lineLimit(1)
                .padding(.top, 168)
            if case .updating(let pct) = kind {
                // main.cpp UPDATE_PCT_Y: the percentage in the mono font, under the line.
                Text("\(pct)%")
                    .font(.custom(BrandFonts.mono, fixedSize: 12))
                    .foregroundStyle(sub)
                    .padding(.top, 196)
            }
        }
    }

    private var updatePct: Int {
        if case .updating(let pct) = kind { return pct }
        return 0
    }

    /// The logo mark: a hollow square (9 % stroke) and a small square (24 %) low right inside it.
    private var mark: some View {
        let s: CGFloat = 60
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
        if flashes && !reduceMotion {
            // The box's searching / updating flash: half a second on, half off.
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let on = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                Rectangle().fill(on ? markColour : bg).frame(width: side, height: side)
            }
        } else {
            Rectangle().fill(markColour).frame(width: side, height: side)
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
    @Environment(\.uiScale) private var ui
    @Environment(\.theme) private var theme

    var body: some View {
        Button { SpotifyApp.open() } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: 15 * ui, weight: .bold))
                Text("Open Spotify")
                    .themeText(.button)
            }
            .foregroundStyle(theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 52 * ui)
            .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityHint("Opens Spotify so you can pick something to play")
    }
}

/// Where the header's logo mark and "the box" sit on screen (global coordinates), so the launch intro can fly
/// its logo there (owner, 2026-12-05: "it will move to the top left corner like the home screen").
struct IntroTarget: Equatable {
    var mark: CGRect?
    var word: CGRect?
}

struct IntroTargetKey: PreferenceKey {
    static let defaultValue = IntroTarget()
    static func reduce(value: inout IntroTarget, nextValue: () -> IntroTarget) {
        let next = nextValue()
        if value.mark == nil { value.mark = next.mark }
        if value.word == nil { value.word = next.word }
    }
}

private struct IntroCoveringKey: EnvironmentKey {
    static let defaultValue = false
}

/// Where the player's box and Settings' box card are, measured in the "coverFlight" space, so the flying copy is
/// moved between the two by plain frames (it used matchedGeometryEffect, which showed nothing when the card sat
/// inside Settings' NavigationStack and had not been laid out yet: owner, 2026-12-08, "i dont even see the box move").
struct CoverFrames: Equatable {
    var player: CGRect?
    var card: CGRect?
}

struct CoverFrameKey: PreferenceKey {
    static var defaultValue = CoverFrames()
    static func reduce(value: inout CoverFrames, nextValue: () -> CoverFrames) {
        let next = nextValue()
        if let p = next.player { value.player = p }
        if let c = next.card { value.card = c }
    }
}

extension View {
    /// Reports this view's frame as the player's box (`card: false`) or Settings' card box (`card: true`).
    func coverFrameSource(card: Bool) -> some View {
        background(GeometryReader { g in
            let frame = g.frame(in: .named("coverFlight"))
            Color.clear.preference(key: CoverFrameKey.self,
                                   value: card ? CoverFrames(player: nil, card: frame) : CoverFrames(player: frame, card: nil))
        })
    }
}

/// The cover's flight into Settings' box card (`NowPlayingScreen.setSettings`).
struct CoverFlight {
    let namespace: Namespace.ID
    /// The flying copy follows the card (true) or the player's cover (false).
    let atCard: Bool
    /// The copy is up: the card hides its own picture meanwhile.
    let flying: Bool
    /// What the player's box shows in front and tucked behind, so the card is the same box (owner,
    /// 2026-12-06: the box and the photo behind it move as one piece).
    var front: UIImage? = nil
    var back: UIImage? = nil
    /// Tapping the card's box flips it like tapping the cover on Now (photo / song swap).
    var onFlip: (() -> Void)? = nil
    /// The box's turns so far (one 360 per swap), shared so the card spins with the player's box.
    var turns: Double = 0
    /// The status light's glow behind the box, so the card and the flying copy carry it too.
    var glow: Color? = nil
    var glowRainbow = false
    /// The GIF on the box, when one is up (it keeps playing on the card and on the flying copy), with the loop
    /// count and length `ArtStage` uses to keep it in step with the box.
    var animation: UIImage? = nil
    var animationLoop = 0
    var animationLoopSeconds: Double? = nil
}

private struct CoverFlightKey: EnvironmentKey {
    static let defaultValue: CoverFlight? = nil
}

private struct IntroHidesAppKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The launch intro is up: the header hides its logo, which the intro's logo is flying in to replace.
    var introCovering: Bool {
        get { self[IntroCoveringKey.self] }
        set { self[IntroCoveringKey.self] = newValue }
    }

    var coverFlight: CoverFlight? {
        get { self[CoverFlightKey.self] }
        set { self[CoverFlightKey.self] = newValue }
    }

    /// The launch intro hasn't started flying yet: the app's pieces wait, then move into place like the Live
    /// switch as the logo flies (owner, 2026-12-05).
    var introHidesApp: Bool {
        get { self[IntroHidesAppKey.self] }
        set { self[IntroHidesAppKey.self] = newValue }
    }
}

/// Launch intro (Figma "00a Launch"): the box's logo with its inner square running through the rainbow, as
/// the box does at power-on. It stops on white, then the logo and "the box" fly up into the header's top-left
/// corner while the screen behind them fades in (owner, 2026-12-05), and the header's own logo takes over in
/// the same place. With no header to land on (signed out) or Reduce Motion, it fades out instead.
struct LaunchIntro: View {
    @Environment(\.uiScale) private var ui
    let target: IntroTarget
    /// The app's pieces can come in now (the logo starts flying, or the intro starts fading).
    var onReveal: () -> Void = {}
    /// Called when it is done; `fade` = take it away with a fade (it did not land in the header).
    let onFinished: (_ fade: Bool) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    /// The rainbow has stopped on white (the ink colour).
    @State private var settled = false
    @State private var flying = false
    @State private var wordSize: CGSize = .zero
    /// The header has said where its logo is. Kept in state, not read from `target` in `run()`: that task
    /// holds the view as it was at launch, before the header reported, so it always faded (owner,
    /// 2026-12-06: the logo should fly to the corner).
    @State private var hasLanding = false

    /// The logo is drawn at this side and scaled when it flies, so its stroke shrinks with it.
    private static let side: CGFloat = 88
    private static let wordGap: CGFloat = 26

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let markTo = target.mark.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
            let wordTo = target.word.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
            let landing = flying && markTo != nil
            let centre = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2 - 30)
            ZStack {
                theme.background
                    .opacity(flying ? 0 : 1)
                Text("LOOKING FOR YOUR BOX")
                    .font(.custom(BrandFonts.mono, fixedSize: 11))
                    .tracking(1.2)
                    .foregroundStyle(theme.inkSoft)
                    .position(x: geo.size.width / 2, y: geo.size.height - geo.safeAreaInsets.bottom - 40)
                    .opacity(flying || settled ? 0 : 1)
                mark(landing: landing)
                    .scaleEffect(landing ? (markTo?.width ?? Self.side) / Self.side : 1)
                    .position(landing ? CGPoint(x: markTo!.midX, y: markTo!.midY) : centre)
                Text("the box")
                    .font(.custom(BrandFonts.display, fixedSize: 36).weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .fixedSize()
                    .background(GeometryReader { g in
                        Color.clear.onAppear { wordSize = g.size }
                    })
                    .scaleEffect(landing && wordSize.width > 0 ? (wordTo?.width ?? wordSize.width) / wordSize.width : 1)
                    .position(landing && wordTo != nil
                              ? CGPoint(x: wordTo!.midX, y: wordTo!.midY)
                              : CGPoint(x: centre.x, y: centre.y + Self.side / 2 + Self.wordGap + wordSize.height / 2))
            }
        }
        .ignoresSafeArea()
        .onAppear { hasLanding = target.mark != nil }
        .onChange(of: target) { hasLanding = $0.mark != nil }
        .task { await run() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("the box. Looking for your box")
    }

    private func run() async {
        if reduceMotion {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            onReveal()
            onFinished(true)
            return
        }
        // About one turn of the rainbow, then it eases onto white.
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        withAnimation(.easeInOut(duration: 0.35)) { settled = true }
        try? await Task.sleep(nanoseconds: 450_000_000)
        onReveal()
        guard hasLanding else {
            onFinished(true)
            return
        }
        // The same glide as the keychain's flight into Settings' box card.
        withAnimation(.spring(response: 0.55, dampingFraction: 0.9)) { flying = true }
        try? await Task.sleep(nanoseconds: 750_000_000)
        onFinished(false)
    }

    /// Drawn at 88 pt. At rest: the box's own logo (square corners, a 24 % square at 54.5 %). Landing: the
    /// header's (`BrandMark`: 3/19 corners, a 36 % square 35 % of its side past the centre), so it hands over
    /// without a jump.
    private func mark(landing: Bool) -> some View {
        let s = Self.side
        let inner = landing ? s * 0.36 : 21
        let at = landing ? (s - inner) / 2 + inner * 0.35 : 48
        return TimelineView(.animation(paused: settled || reduceMotion)) { context in
            let hue = (context.date.timeIntervalSince(start) / 2.5).truncatingRemainder(dividingBy: 1)
            let colour = settled || reduceMotion ? theme.ink : Color(hue: hue, saturation: 0.85, brightness: 1)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(colour)
                    .frame(width: 60, height: 60)
                    .blur(radius: 36)
                    .opacity(settled || reduceMotion ? 0 : 0.55)
                    .offset(x: 14, y: 14)
                // Centred on the edge like the header's 2 pt stroke at 19 pt, so it lands to the pixel.
                RoundedRectangle(cornerRadius: landing ? s * 3 / 19 : 0)
                    .stroke(theme.ink, lineWidth: s * 2 / 19)
                    .frame(width: s, height: s)
                RoundedRectangle(cornerRadius: landing ? s / 19 : 0)
                    .fill(colour)
                    .frame(width: inner, height: inner)
                    .offset(x: at, y: at)
            }
            .frame(width: s, height: s)
        }
    }
}

// MARK: - The music bar in the header while Settings is open (owner, 2026-12-09)

/// The header's small controls and bar: they drop in from above once the player's own have sunk away (a beat
/// later), and lift away first on the way back.
struct DropIn: ViewModifier {
    let shown: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: shown || reduceMotion ? 0 : -16)
            .opacity(shown ? 1 : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.15)
                       : (shown ? FluidSpring.move.delay(0.14) : FluidSpring.snap), value: shown)
    }
}

/// The song's thin bar: where the song is, in the status light's colour.
struct HeaderMiniBar: View {
    let clock: SongClock?
    let color: Color
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(theme.rule)
                    Rectangle().fill(color)
                        .frame(width: g.size.width * CGFloat(clock?.fraction(at: ctx.date) ?? 0))
                }
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

/// Previous / play-pause / next, small, like the main screen's (play / pause in its filled square).
struct HeaderMiniControls: View {
    @ObservedObject var spotifyManager: SpotifyManager
    var photoUp = false
    var onPhoto: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            button("backward.fill", label: "Previous track") { Task { await spotifyManager.skipToPrevious() } }
            // Like the main screen's: play / pause in its filled square with the same morphing glyph
            // (owner, 2026-12-09: "missing the box around the play button").
            Button {
                if photoUp { onPhoto(); return }
                let play = !spotifyManager.isPlaying
                Task { _ = await spotifyManager.setPlaying(play) }
            } label: {
                MorphGlyph(state: photoUp ? .photo : (spotifyManager.isPlaying ? .pause : .play),
                           color: theme.onPrimary, size: 13)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
            .accessibilityLabel(photoUp ? "Back to the song" : (spotifyManager.isPlaying ? "Pause" : "Play"))
            button("forward.fill", label: "Next track") { Task { await spotifyManager.skipToNext() } }
        }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.control)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(label)
    }
}
