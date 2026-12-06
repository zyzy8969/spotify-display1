import SwiftUI

/// Swipe through every transition one card at a time, like a dating app: right (or the heart) keeps
/// it switched on, left (or the cross) switches it off. Each card loops the real effect from the
/// current song's cover to the next queued one (`TransitionPreviewStore`, same as the picker rows).
/// Every swipe writes straight to `TransitionPrefs`, so leaving halfway keeps what was decided.
/// Opened from `TransitionPickerView`, whose `onChange(of: disabledRaw)` (still live under this
/// sheet) sends the new mask to the board, so this view doesn't send it a second time.
struct TransitionSwipeView: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TransitionPrefs.storageKey) private var disabledRaw = ""
    /// How fast the card's example plays, for watching an effect slowly or at full pace. Several can
    /// be picked: each loop then plays at the next one in turn. Only the preview: it doesn't change
    /// the speed the board plays at (that's the picker's Speed row). Stored as "0.5,1.3".
    @AppStorage(Self.previewSpeedsKey) private var previewSpeedsRaw = "1"
    static let previewSpeedsKey = "swipePreviewSpeeds"
    private let previewSpeeds: [(label: String, rate: String, value: Double)] = [
        ("Slo-mo", "0.25x", 0.25), ("Slow", "0.5x", 0.5), ("Normal", "1x", 1.0), ("Fast", "1.3x", 1.3),
    ]

    private struct Decision {
        let id: Int
        let liked: Bool
        /// Whether it was on before this swipe, so undo puts it back exactly.
        let wasOn: Bool
    }

    private let deck = TransitionCatalog.all
    @State private var index = 0
    @State private var history: [Decision] = []
    @State private var drag: CGSize = .zero
    /// Card flying off screen: +1 right (keep), -1 left (off).
    @State private var flying: CGFloat = 0

    /// How far a drag must go before letting go counts as a swipe.
    private let threshold: CGFloat = 110

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, theme.margin)
            Spacer(minLength: 12)
            if index < deck.count {
                cardStack
                    .padding(.horizontal, theme.margin)
                Spacer(minLength: 20)
                controls
                    .padding(.bottom, 28)
                Spacer(minLength: 0)
            } else {
                finished
                    .padding(.horizontal, theme.margin)
                Spacer()
            }
        }
        .background(theme.background.ignoresSafeArea())
        .onAppear {
            TransitionPreviewStore.shared.refreshCovers(
                boardFrame: bleManager.boardFrame, albumArt: bleManager.currentAlbumArt, opening: true)
            prefetch()
        }
        .onChange(of: bleManager.boardFrame) { _ in refreshCovers() }
        .onChange(of: bleManager.currentAlbumArt) { _ in refreshCovers() }
    }

    private func refreshCovers() {
        TransitionPreviewStore.shared.refreshCovers(
            boardFrame: bleManager.boardFrame, albumArt: bleManager.currentAlbumArt, opening: false)
    }

    /// Start rendering the next two cards so they're ready by the time they come up.
    private func prefetch() {
        for i in (index + 1)...(index + 2) where i < deck.count {
            TransitionPreviewStore.shared.request(deck[i].id)
        }
    }

    // MARK: - Top bar

    /// Figma: "Close" left, "12 OF 107 · 42 ON" in mono in the middle, undo on the right.
    private var topBar: some View {
        let enabled = TransitionPrefs.enabledCount(disabledRaw: disabledRaw)
        let position = min(index + 1, deck.count)
        return ZStack {
            Text("\(position) of \(deck.count) \u{00B7} \(enabled) on")
                .themeText(.eyebrow)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
                .accessibilityLabel("\(position) of \(deck.count), \(enabled) switched on")
            HStack {
                Button { dismiss() } label: {
                    Text("Close")
                        .themeText(.rowValue)
                        .foregroundStyle(theme.ink)
                        .frame(minWidth: 44 * ui, minHeight: 44 * ui, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                Spacer()
                Button { undo() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 16 * ui, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .frame(width: 44 * ui, height: 44 * ui, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                .disabled(history.isEmpty)
                .opacity(history.isEmpty ? 0.3 : 1)
                .accessibilityLabel("Undo")
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Preview speed

    /// Picked speeds in the menu's order (slowest first); never empty.
    private var selectedSpeeds: [Double] {
        let picked = Set(previewSpeedsRaw.split(separator: ",").compactMap { Double($0) })
        let ordered = previewSpeeds.map(\.value).filter { picked.contains($0) }
        return ordered.isEmpty ? [1.0] : ordered
    }

    /// Tap toggles a speed in or out; the last one picked can't be removed.
    private func toggleSpeed(_ value: Double) {
        var picked = Set(selectedSpeeds)
        if picked.contains(value) {
            guard picked.count > 1 else { return }
            picked.remove(value)
        } else {
            picked.insert(value)
        }
        previewSpeedsRaw = previewSpeeds.map(\.value).filter { picked.contains($0) }
            .map { String($0) }.joined(separator: ",")
    }

    /// "PREVIEW 0.25x 0.5x 1x 1.3x" as small square chips; several can be on (each loop plays the next).
    private var speedPicker: some View {
        HStack(spacing: 6) {
            Text("Preview")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .padding(.trailing, 2)
                .accessibilityHidden(true)
            ForEach(previewSpeeds, id: \.value) { option in
                let selected = selectedSpeeds.contains(option.value)
                Button {
                    toggleSpeed(option.value)
                } label: {
                    Text(option.rate.replacingOccurrences(of: "x", with: "\u{00D7}"))
                        .themeText(.eyebrow)
                        .monospacedDigit()
                        .foregroundStyle(selected ? theme.onPrimary : theme.inkSoft)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 24 * ui)
                        .background(
                            RoundedRectangle(cornerRadius: 2)
                                .fill(selected ? theme.primaryFill : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(selected ? Color.clear : theme.rule, lineWidth: 1)
                        )
                        // 44 pt tall target around the small chip.
                        .frame(minHeight: 44 * ui)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) preview, \(option.rate)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: - Cards

    private var cardStack: some View {
        ZStack {
            // The card underneath, so the deck reads as a stack.
            if index + 1 < deck.count {
                card(deck[index + 1], live: false)
                    .scaleEffect(0.94 + 0.06 * min(1, abs(drag.width) / threshold))
                    .opacity(0.6)
                    .accessibilityHidden(true)
            }
            card(deck[index], live: true)
                .offset(x: drag.width + flying * 600, y: drag.height * 0.25)
                .rotationEffect(.degrees(Double(drag.width + flying * 600) / 22))
                .overlay(stamps)
                .gesture(swipeGesture)
        }
        .id(index)
    }

    private func card(_ info: TransitionInfo, live: Bool) -> some View {
        let wasOn = !TransitionPrefs.disabledSet(from: disabledRaw).contains(info.id)
        return VStack(alignment: .leading, spacing: 6) {
            cardMain(info, live: live)
                // The picture and words are one VoiceOver element carrying the swipe actions; the
                // preview-speed chips below stay separate buttons.
                .accessibilityElement(children: .combine)
                .accessibilityValue(wasOn ? Text("On now") : Text("Off now"))
                .accessibilityHint("Swipe right to keep it on, left to switch it off")
                .accessibilityAction(named: "Keep on") { decide(liked: true) }
                .accessibilityAction(named: "Switch off") { decide(liked: false) }
            HStack(spacing: 8) {
                if live {
                    // No picking (owner, 2026-12-04): each loop plays at the next speed, labelled.
                    Text("Plays at every speed in turn")
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.inkFaint)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                Text(wasOn ? "On now" : "Off now")
                    .themeText(.eyebrow)
                    .foregroundStyle(wasOn ? theme.spotify : theme.inkFaint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 2)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(theme.artSurface)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
        )
    }

    /// Live preview, name in sheetTitle with "#index" on the right, then the blurb (Figma "07").
    private func cardMain(_ info: TransitionInfo, live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if live {
                    LoopingTransitionPreview(id: info.id, duration: info.duration,
                                             speeds: previewSpeeds.map(\.value), showsSpeed: true, hiRes: true)
                } else if let cover = TransitionPreviewStore.shared.placeholderA {
                    // The card underneath: the real cover A, like the main screen's, not the sample.
                    Image(decorative: cover, scale: 1).resizable().interpolation(.medium)
                } else {
                    SampleCover(variant: 0)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(info.name)
                        .themeText(.sheetTitle)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                    if info.quick {
                        Text("quick")
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.inkFaint)
                    }
                    Spacer(minLength: 4)
                    Text("#\(info.id)")
                        .themeText(.eyebrow)
                        .monospacedDigit()
                        .foregroundStyle(theme.inkFaint)
                }
                Text(info.blurb)
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
    }

    /// "KEEP" / "NOPE" stamps that fade in with the drag.
    private var stamps: some View {
        let x = drag.width + flying * threshold
        return ZStack(alignment: .top) {
            stamp("KEEP", color: theme.spotify, angle: -14)
                .opacity(Double(max(0, min(1, x / threshold))))
                .frame(maxWidth: .infinity, alignment: .leading)
            stamp("NOPE", color: theme.destructive, angle: 14)
                .opacity(Double(max(0, min(1, -x / threshold))))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(28)
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stamp(_ text: String, color: Color, angle: Double) -> some View {
        Text(text)
            .font(.system(size: 26 * ui, weight: .heavy, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(color, lineWidth: 3))
            .rotationEffect(.degrees(angle))
    }

    private var swipeGesture: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                // A quick flick counts even if it didn't travel far.
                let projected = value.predictedEndTranslation.width
                if value.translation.width > threshold || projected > threshold * 2.5 {
                    decide(liked: true)
                } else if value.translation.width < -threshold || projected < -threshold * 2.5 {
                    decide(liked: false)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { drag = .zero }
                }
            }
    }

    // MARK: - Buttons

    /// Figma: an outlined square cross labelled OFF and a filled square heart labelled KEEP ON.
    private var controls: some View {
        HStack(spacing: 40) {
            squareButton(system: "xmark", caption: "Off", filled: false, label: "Switch off") {
                decide(liked: false)
            }
            squareButton(system: "heart.fill", caption: "Keep on", filled: true, label: "Keep on") {
                decide(liked: true)
            }
        }
    }

    private func squareButton(system: String, caption: String, filled: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: system)
                    .font(.system(size: 22 * ui, weight: .bold))
                    .foregroundStyle(filled ? theme.onPrimary : theme.ink)
                    .frame(width: 64 * ui, height: 64 * ui)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(filled ? theme.primaryFill : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(filled ? Color.clear : theme.inkSoft, lineWidth: 1.5)
                    )
                Text(caption)
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(label)
    }

    // MARK: - Done

    private var finished: some View {
        let kept = history.filter(\.liked).count
        let enabled = TransitionPrefs.enabledCount(disabledRaw: disabledRaw)
        return VStack(alignment: .leading, spacing: 14) {
            Text("All done")
                .themeText(.heading)
                .foregroundStyle(theme.ink)
            Text("You kept \(kept) of the \(history.count) you swiped. \(enabled) of \(deck.count) are switched on now; the display picks from those at random.")
                .themeText(.lead)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if enabled == 0 {
                Text("None are on, so new covers will appear at once with no transition.")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 22) {
                textButton("Undo last") { undo() }
                textButton("Start over") {
                    history = []
                    index = 0
                    prefetch()
                }
                textButton("Done") { dismiss() }
            }
            .padding(.top, 4)
        }
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .underline()
                .frame(minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - State

    private func decide(liked: Bool) {
        guard index < deck.count, flying == 0 else { return }
        let info = deck[index]
        var off = TransitionPrefs.disabledSet(from: disabledRaw)
        history.append(Decision(id: info.id, liked: liked, wasOn: !off.contains(info.id)))
        if liked { off.remove(info.id) } else { off.insert(info.id) }
        disabledRaw = TransitionPrefs.raw(from: off)

        if reduceMotion {
            advance()
            return
        }
        withAnimation(.easeIn(duration: 0.22)) { flying = liked ? 1 : -1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { advance() }
    }

    private func advance() {
        flying = 0
        drag = .zero
        index += 1
        prefetch()
    }

    private func undo() {
        // Not while a card is flying off: its pending advance() would skip past the restored card.
        guard flying == 0, let last = history.popLast() else { return }
        var off = TransitionPrefs.disabledSet(from: disabledRaw)
        if last.wasOn { off.remove(last.id) } else { off.insert(last.id) }
        disabledRaw = TransitionPrefs.raw(from: off)
        flying = 0
        drag = .zero
        index = max(0, index - 1)
    }
}
