import SwiftUI
import UIKit

/// Day <-> night (and theme) changes fade instead of snapping (owner, 2026-11-23: "dark mode should
/// fade into black"). `preferredColorScheme` can't be animated, so this snapshots the whole window
/// (open sheets included), applies `change` underneath, and fades the snapshot out. A plain fade is
/// fine under Reduce Motion.
enum ThemeFade {
    @MainActor static func perform(duration: TimeInterval = 0.45, _ change: () -> Void) {
        guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow),
              let snapshot = window.snapshotView(afterScreenUpdates: false) else {
            change()
            return
        }
        snapshot.frame = window.bounds
        snapshot.isUserInteractionEnabled = false
        window.addSubview(snapshot)
        change()
        UIView.animate(withDuration: duration, delay: 0.03, options: [.curveEaseInOut]) {
            snapshot.alpha = 0
        } completion: { _ in
            snapshot.removeFromSuperview()
        }
    }
}

/// Which sheet is open over the main screen.
enum Panel: String, Identifiable {
    case settings
    case transitions

    var id: String { rawValue }
}

/// Lays `content` out to fill the screen (so its Spacers spread controls apart), and only falls
/// back to scrolling when it cannot fit, e.g. at the largest accessibility text sizes or on a
/// short screen in landscape. Content heights here change only with the text-size setting, so
/// the choice does not flip during a transfer.
struct FitOrScroll<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView(.vertical, showsIndicators: false) {
                content()
            }
        }
    }
}

/// Top of a sheet: a 44pt close control (swipe-down also dismisses) and the sheet's title.
struct SheetHeader: View {
    let title: String
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 22

    @Environment(\.tabPage) private var tabPage

    var body: some View {
        if let tabPage {
            // A page opened from Now's header (Library, Settings): "‹ Now" and a big title (Figma).
            StatsSubpageHeader(backTitle: "Now", title: title, onClose: tabPage)
                .padding(.top, 4)
        } else {
            sheetBar
        }
    }

    private var sheetBar: some View {
        HStack(spacing: 2) {
            Button(action: onClose) {
                GlyphIcon(glyph: .chevronDown, color: theme.backTint, size: iconSize)
                    .frame(width: max(44, iconSize + 12), height: max(44, iconSize + 12))
                    .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
            .accessibilityLabel(theme.id.text(.close))
            .padding(.leading, -11)

            Text(title)
                .themeText(.sheetTitle)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
    }
}

// MARK: - Theme motion

/// Swaps `content` with the theme's own motion whenever `key` changes (song title, play/pause glyph).
/// Crayon pops in with a little tilt, Quiet blurs into focus, Keyring rolls up like a flip display.
/// Exits are shorter than entrances. Reduce Motion: a plain crossfade for every theme.
struct ThemedChange<Content: View>: View {
    let key: String
    @ViewBuilder let content: () -> Content

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            content()
                .id(key)
                .transition(transition)
        }
        // Only the ticker needs a window: its words slide in from below the line they sit on.
        .clipShape(Rectangle().inset(by: rolls ? 0 : -400))
        .animation(animation, value: key)
    }

    private var rolls: Bool { theme.motion == .ticker && !reduceMotion }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        switch theme.motion {
        case .bouncy:
            return .asymmetric(
                insertion: .modifier(active: PopEffect(scale: 0.78, angle: -7, opacity: 0),
                                     identity: PopEffect(scale: 1, angle: 0, opacity: 1)),
                removal: .opacity.animation(.easeOut(duration: 0.1))
            )
        case .soft:
            // A light blur (owner, 2026-12-06: spamming buttons was choppy; a 12 pt blur on every swap
            // cost too much), and a short exit so quick changes don't pile up.
            return .asymmetric(
                insertion: .modifier(active: BlurFadeEffect(radius: 4, opacity: 0),
                                     identity: BlurFadeEffect(radius: 0, opacity: 1)),
                removal: .opacity.animation(.easeOut(duration: 0.12))
            )
        case .ticker:
            return .asymmetric(
                insertion: .move(edge: .bottom).combined(with: .opacity),
                removal: .move(edge: .top).combined(with: .opacity).animation(.easeIn(duration: 0.16))
            )
        }
    }

    private var animation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        switch theme.motion {
        case .bouncy: return .spring(response: 0.42, dampingFraction: 0.58)
        case .soft: return .easeOut(duration: 0.25)
        case .ticker: return .timingCurve(0.16, 1, 0.3, 1, duration: 0.36)
        }
    }
}

private struct PopEffect: ViewModifier {
    let scale: CGFloat
    let angle: Double
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .rotationEffect(.degrees(angle))
            .opacity(opacity)
    }
}

private struct BlurFadeEffect: ViewModifier {
    let radius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: radius)
            .opacity(opacity)
    }
}

/// Press feedback in the theme's hand: Crayon squishes and wiggles back, Quiet only dims, Keyring
/// clicks down like a physical button. The hit area never moves (the label does). Reduce Motion: dims.
struct ThemedPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressBody(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct PressBody: View {
        let label: ButtonStyleConfiguration.Label
        let isPressed: Bool
        @Environment(\.theme) private var theme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let p = isPressed
            let motion: ThemeMotion? = reduceMotion ? nil : theme.motion
            label
                .scaleEffect(p ? (motion == .bouncy ? 0.84 : (motion == .ticker ? 0.96 : 1)) : 1)
                .rotationEffect(.degrees(p && motion == .bouncy ? -5 : 0))
                .offset(y: p && motion == .ticker ? 2 : 0)
                .scaleEffect(p && motion == .soft ? 0.97 : 1)
                .opacity(p && (motion == .soft || motion == nil) ? 0.6 : 1)
                .animation(animation(pressed: p, motion: motion), value: p)
        }

        private func animation(pressed: Bool, motion: ThemeMotion?) -> Animation {
            switch motion {
            case .bouncy:
                // Squish quickly, spring back with a wobble.
                return pressed ? .easeOut(duration: 0.08) : .spring(response: 0.32, dampingFraction: 0.45)
            case .ticker:
                return .easeOut(duration: pressed ? 0.05 : 0.12)
            case .soft, nil:
                // A spring picks up from wherever it is, so rapid taps never jump (was a 0.25 s ease).
                return .spring(response: pressed ? 0.12 : 0.22, dampingFraction: 0.9)
            }
        }
    }
}

// MARK: - Quiet: the cover lights the room

/// Quiet's signature: a soft glow of the current cover spreading from behind it, as if the picture
/// lit a dark room. It is masked to a pool around the cover so the header and the words under the
/// cover stay on the plain page (their contrast never depends on the cover). Cheap: a tiny image,
/// blurred, then scaled up; it only changes when the cover does (a slow crossfade).
/// Reduce Transparency: off.
struct AmbientArt: View {
    let image: UIImage?
    /// Centre of the glow, as a fraction of the screen (where the big cover sits).
    var center: UnitPoint = UnitPoint(x: 0.5, y: 0.36)

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let small = CGSize(width: 48, height: 48 * h / w)
            ZStack {
                if let image, !reduceTransparency {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: small.width, height: small.height)
                        .clipped()
                        .blur(radius: 6, opaque: true)
                        .scaleEffect(w / small.width, anchor: .topLeading)
                        .frame(width: w, height: h, alignment: .topLeading)
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                }
            }
            .frame(width: w, height: h)
            .opacity(theme.colorScheme == .dark ? 0.5 : 0.32)
            .mask(
                RadialGradient(
                    colors: [.black, .black.opacity(0.55), .clear],
                    center: center,
                    startRadius: 0,
                    endRadius: w * 0.72
                )
            )
            .animation(.easeInOut(duration: 0.9), value: image.map { ObjectIdentifier($0) })
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Keyring: the keychain is the picture

/// Sizes for `KeychainHousing`, outside the generic view so callers can ask for them.
enum KeychainMetrics {
    /// Case width as a share of the art slot.
    static let caseShare: CGFloat = 0.94
    /// Side bezel as a share of the case width.
    static let bezelShare: CGFloat = 0.065
    /// Keyring's slot is this share of the bare cover's, so case + ring take about the same height.
    static let slotShare: CGFloat = 0.9

    static func caseWidth(for side: CGFloat) -> CGFloat { side * caseShare }

    static func screenSide(for side: CGFloat) -> CGFloat {
        let caseWidth = caseWidth(for: side)
        return (caseWidth - 2 * caseWidth * bezelShare).rounded(.down)
    }
}

/// Keyring's signature: the keychain drawn around its screen, so what you see is what is on your keys.
/// A square screen like the board's 240x240 panel, a deeper chin with the link light, a key ring on
/// top. The light is lit in the signal colour while the keychain is linked (a hollow ring when not);
/// the header's Display dot says the same in words, so the drawing itself is hidden from VoiceOver.
struct KeychainHousing<Screen: View>: View {
    let housing: Housing
    /// Width of the art slot; the case fills most of it.
    let side: CGFloat
    let linked: Bool
    /// The case, ring and link light are drawn. Off (nerd mode's small corner cover): they shrink to
    /// nothing and fade, leaving just the screen, `side` wide. The view tree is the same either way,
    /// so switching modes animates the cover's move and resize instead of swapping two views.
    var chrome = true
    /// Drawn behind the case (the peeking photo card).
    var behindCase: AnyView? = nil
    @ViewBuilder let screen: () -> Screen

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let caseWidth = chrome ? KeychainMetrics.caseWidth(for: side) : side
        let bezel = chrome ? caseWidth * KeychainMetrics.bezelShare : 0
        let screenSide = chrome ? KeychainMetrics.screenSide(for: side) : side
        // The box (owner, 2026-12-03/04): screen centred in a black case, no light on the front.
        let chin = bezel
        let caseHeight = screenSide + bezel + chin
        let chromeOpacity: Double = chrome ? 1 : 0
        let caseShape = RoundedRectangle(cornerRadius: max(3, caseWidth * 0.035))

        // No key ring on top (owner, 2026-12-05: "remove the keyring from the top of the chain").
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if let behindCase {
                    behindCase.accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    screen()
                        .padding(.top, bezel)
                    Color.clear.frame(height: chin)
                }
                .frame(width: caseWidth, height: caseHeight, alignment: .top)
                .background(caseShape.fill(housing.body).opacity(chromeOpacity))
                .overlay(caseShape.strokeBorder(housing.edge, lineWidth: 1.5).opacity(chromeOpacity))
                .shadow(color: .black.opacity((theme.colorScheme == .dark ? 0.5 : 0.2) * chromeOpacity),
                        radius: 14, x: 0, y: 10)
            }
        }
        .frame(width: side)
    }

    private func linkLight(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(housing.ring, lineWidth: 1.5)
                .opacity(linked ? 0 : 1)
            Circle()
                .fill(theme.display)
                .shadow(color: theme.display.opacity(0.8), radius: size * 0.6)
                .opacity(linked ? 1 : 0)
                .scaleEffect(linked || reduceMotion ? 1 : 0.4)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.6), value: linked)
        .accessibilityHidden(true)
    }
}

/// Fill behind the primary (Connect Spotify) button: a crayon-coloured blob or a clean capsule.
struct PrimaryButtonBackground: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = WobbleRoundedRect(cornerRadius: theme.buttonCornerRadius, amplitude: theme.wobble * 1.2, seed: 51)
        ZStack {
            shape.fill(theme.primaryFill)
            if theme.isWobbly {
                shape.stroke(theme.background.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
            }
        }
    }
}

// MARK: - Tabs

/// Now and the two pages its header opens (Figma, 2026-12-05: no bottom bar).
enum AppTab: String, CaseIterable, Identifiable {
    case now, library, box
    var id: String { rawValue }
}

/// Set on a page shown as a tab: it closes by going back to Now instead of dismissing a sheet.
private struct TabPageKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var tabPage: (() -> Void)? {
        get { self[TabPageKey.self] }
        set { self[TabPageKey.self] = newValue }
    }
}

/// Two or three square segments on one flat panel (Figma: Photos / GIFs, On / All / Shuffle).
/// The chosen one is a raised block in the page colour; switching slides it.
struct BoxSegmented<Value: Hashable>: View {
    @Environment(\.uiScale) private var ui
    @Binding var selection: Value
    let options: [(Value, String)]
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var slot

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let (value, title) = options[i]
                let on = value == selection
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) { selection = value }
                } label: {
                    Text(title)
                        .themeText(.rowValue)
                        .foregroundStyle(on ? theme.ink : theme.inkFaint)
                        .frame(maxWidth: .infinity, minHeight: 36 * ui)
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
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 3).fill(theme.artSurface))
    }
}

// MARK: - Large screens: pages in columns

/// Large screens (owner, 2026-12-06: "with larger screens there should be no scrolling and everything should fit
/// on the screen"): a page's sections flow into 2 or 3 columns side by side when the width allows, in reading
/// order (down the first column, then the next), split where the columns come out most even. Phones are too
/// narrow for two, so they keep the one column they had. Each top-level view of the content is one piece.
struct PageColumns: Layout {
    /// Narrowest a column may be (a phone's panel width times the UI scale).
    var minColumn: CGFloat
    var spacing: CGFloat = 24
    var maxColumns = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minColumn
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = arrange(width: bounds.width, subviews: subviews)
        for (i, point) in plan.places.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), anchor: .topLeading,
                              proposal: ProposedViewSize(width: plan.columnWidth, height: nil))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (places: [CGPoint], columnWidth: CGFloat, height: CGFloat) {
        let fit = width.isFinite ? Int((width + spacing) / (minColumn + spacing)) : 1
        let n = max(1, min(maxColumns, fit, subviews.count))
        let columnWidth = n == 1 ? width : (width - spacing * CGFloat(n - 1)) / CGFloat(n)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
        let starts = Self.split(heights, into: n)
        var places: [CGPoint] = []
        var tallest: CGFloat = 0
        for (c, start) in starts.enumerated() {
            let end = c + 1 < starts.count ? starts[c + 1] : heights.count
            var y: CGFloat = 0
            for i in start..<end {
                places.append(CGPoint(x: CGFloat(c) * (columnWidth + spacing), y: y))
                y += heights[i]
            }
            tallest = max(tallest, y)
        }
        return (places, columnWidth, tallest)
    }

    /// First index of each column, keeping order, so the tallest column is as short as it can be.
    static func split(_ heights: [CGFloat], into n: Int) -> [Int] {
        let m = heights.count
        guard n > 1, m > 1 else { return [0] }
        var prefix = [CGFloat](repeating: 0, count: m + 1)
        for i in 0..<m { prefix[i + 1] = prefix[i] + heights[i] }
        func sum(_ a: Int, _ b: Int) -> CGFloat { prefix[b] - prefix[a] }
        var best: [Int] = [0]
        var bestMax = CGFloat.infinity
        if n == 2 {
            for k in 1..<m {
                let worst = max(sum(0, k), sum(k, m))
                if worst < bestMax { bestMax = worst; best = [0, k] }
            }
        } else {
            for a in 1..<m {
                for b in (a + 1)..<max(a + 2, m) where b < m {
                    let worst = max(sum(0, a), sum(a, b), sum(b, m))
                    if worst < bestMax { bestMax = worst; best = [0, a, b] }
                }
            }
            if best.count < 3 { return split(heights, into: 2) }
        }
        return best
    }
}

extension View {
    /// No bounce when the page fits (iOS 16.4+), so a page that fits never looks scrollable.
    @ViewBuilder
    func bouncesOnlyWhenNeeded() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}

// MARK: - Fluid motion (apple-design skill, owner 2026-12-09)

/// The app's springs, in Apple's two numbers (response, damping ratio). Critically damped (1.0) for anything that
/// just moves; a little bounce (0.8) only after a gesture threw something.
enum FluidSpring {
    /// Moving or resizing a piece of UI.
    static let move = Animation.spring(response: 0.4, dampingFraction: 1)
    /// A small control answering a tap (toggles, tiles, pickers).
    static let snap = Animation.spring(response: 0.3, dampingFraction: 1)

    /// Apple's momentum projection ("Designing Fluid Interfaces"): how much further a flick at `velocity` points per
    /// second travels before it comes to rest.
    static func project(_ velocity: CGFloat, decelerationRate: CGFloat = 0.998) -> CGFloat {
        (velocity / 1000) * decelerationRate / (1 - decelerationRate)
    }

    /// Soft boundary: the further past the edge, the less it follows.
    static func rubberband(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.55) -> CGFloat {
        (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }

    /// A critically damped spring that starts at the finger's speed: `velocity` points per second, `distance` points
    /// still to go (SwiftUI wants it relative to the distance).
    static func handoff(velocity: CGFloat, distance: CGFloat, response: Double = 0.35) -> Animation {
        let stiffness = pow(2 * Double.pi / response, 2)
        let relative = abs(distance) > 1 ? Double(velocity / distance) : 0
        return .interpolatingSpring(mass: 1, stiffness: stiffness, damping: 2 * stiffness.squareRoot(),
                                    initialVelocity: relative)
    }
}

/// Swipe from the left edge to go back, for pages that open over Now without a navigation stack (Settings, the
/// Library). The page follows the finger 1:1 from where it was grabbed (rubber-banding to the left), the release
/// is projected with Apple's momentum function, and it goes back if the projection passes half the width, else it
/// springs home at the finger's speed. `progress` (0...1) lets what is underneath fade in with the drag.
/// `slidesOut`: finish sliding off before `onBack` (Library); otherwise `onBack` runs at once from where the page
/// is (Settings, whose own close fades it while the cover flies home). Reduce Motion: no tracking, a short swipe
/// just goes back.
struct EdgeSwipeBack: ViewModifier {
    @Binding var progress: CGFloat
    var enabled = true
    var slidesOut = true
    let onBack: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dx: CGFloat = 0
    @State private var width: CGFloat = 390
    /// nil until the first moves say whether this is a sideways drag from the edge (true) or not (false).
    @State private var tracking: Bool?
    @State private var lastX: CGFloat = 0
    @State private var lastT: Date?
    @State private var velocity: CGFloat = 0

    private static let edge: CGFloat = 32

    func body(content: Content) -> some View {
        content
            .offset(x: dx)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { width = max(1, g.size.width) }
                    .onChange(of: g.size.width) { width = max(1, $0) }
            })
            .simultaneousGesture(drag, including: enabled ? .all : .subviews)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { v in
                if tracking == nil {
                    // Decide once, from the first move past the threshold: from the edge and mostly sideways.
                    tracking = v.startLocation.x < Self.edge && abs(v.translation.width) > abs(v.translation.height)
                }
                guard tracking == true else { return }
                let x = v.translation.width
                if let lastT {
                    let dt = v.time.timeIntervalSince(lastT)
                    if dt > 0.004 { velocity = velocity * 0.3 + (x - lastX) / CGFloat(dt) * 0.7 }
                }
                lastX = x
                lastT = v.time
                guard !reduceMotion else { return }
                var cut = Transaction()
                cut.disablesAnimations = true
                withTransaction(cut) {
                    dx = x >= 0 ? x : FluidSpring.rubberband(x, dimension: width)
                    progress = min(1, max(0, dx / width))
                }
            }
            .onEnded { v in
                let wasTracking = tracking == true
                let speed = velocity
                tracking = nil
                lastT = nil
                velocity = 0
                guard wasTracking else { return }
                if reduceMotion {
                    if v.translation.width > 60 { onBack() }
                    return
                }
                let landing = dx + FluidSpring.project(speed)
                if landing > width * 0.5 && speed > -200 {
                    if slidesOut {
                        withAnimation(FluidSpring.handoff(velocity: speed, distance: width - dx)) {
                            dx = width
                            progress = 1
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            var cut = Transaction()
                            cut.disablesAnimations = true
                            withTransaction(cut) { onBack() }
                        }
                    } else {
                        onBack()
                        // The page may be kept (hidden) for next time: back in place once it has faded.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            var cut = Transaction()
                            cut.disablesAnimations = true
                            withTransaction(cut) { dx = 0; progress = 0 }
                        }
                    }
                } else {
                    withAnimation(FluidSpring.handoff(velocity: speed, distance: -dx)) {
                        dx = 0
                        progress = 0
                    }
                }
            }
    }
}

extension View {
    /// See `EdgeSwipeBack`.
    func edgeSwipeBack(progress: Binding<CGFloat>, enabled: Bool = true, slidesOut: Bool = true,
                       onBack: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBack(progress: progress, enabled: enabled, slidesOut: slidesOut, onBack: onBack))
    }
}
