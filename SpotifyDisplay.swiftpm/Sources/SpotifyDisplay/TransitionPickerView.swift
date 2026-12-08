import SwiftUI

/// Chooses which transitions the board may use (Figma "03 Transition sheet"). A 3-column grid of
/// square tiles, each looping the real effect; tap a tile to switch it on or off, hold it for its own
/// speed. The choice is stored as the list of switched-off indices (`TransitionPrefs`) and sent to the
/// board as a bitmask (BLE_PROTOCOL 1.12), so it applies to cache hits and new songs alike.
struct TransitionPickerView: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TransitionPrefs.storageKey) private var disabledRaw = ""
    /// Custom speeds ("id:percent") and the random-speed switch (BLE_PROTOCOL 1.14).
    @AppStorage(TransitionSpeeds.storageKey) private var speedsRaw = ""
    @AppStorage(TransitionSpeeds.randomKey) private var randomSpeed = TransitionSpeeds.randomDefault
    @State private var showSwipe = false
    @State private var confirmReset = false
    @AppStorage(TransitionSwipeView.previewSpeedsKey) private var swipePreviewSpeedsRaw = "1"
    /// Filters the grid by name or description ("wipe", "pixel", "spin"...). Empty = everything.
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var listFilter: Filter = .all
    /// The "More" section (bulk shortcuts, groups, reset) is folded away until asked for.
    @State private var showMore = false
    /// The page opens on a dozen favourites; the full list, search and tools are one tap away
    /// (owner, 2026-12-08: "i do want to simplify").
    @State private var showAll = false
    private static let favouriteIDs = [22, 19, 0, 21, 18, 3, 12, 4, 27, 26, 91, 99]

    /// On = only switched-on ones, All = every transition. Shuffle isn't a filter: it opens the swipe deck.
    private enum Filter: Hashable { case on, all, shuffle }

    /// Speeds offered when a tile is held (percent of normal).
    private let speedChoices = [40, 50, 75, 100, 130]

    // Three across on phones; more on wider screens, so big screens scroll less (owner, 2026-12-06).
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 10, alignment: .top)]

    var body: some View {
        let enabled = TransitionPrefs.enabledCount(disabledRaw: disabledRaw)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                // Speed first (owner, 2026-12-04: "speed should be on the top").
                speedSection
                    .padding(.top, 14)
                if showAll {
                    filterControl(enabled: enabled)
                        .padding(.top, 22)
                    searchField
                        .padding(.top, 10)
                }
                if !bleManager.boardSupportsTransitionMask && bleManager.isConnected {
                    Text("This display's firmware is older than BLE protocol 1.12, so it picks from every transition no matter what is switched on here. Flash the new firmware to use this list.")
                        .themeText(.footnote)
                        .foregroundStyle(theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
                if showAll {
                    grid(enabled: enabled)
                        .padding(.top, 14)
                    swipeLink
                        .padding(.top, 14)
                    moreSection
                        .padding(.top, 18)
                } else {
                    favourites(enabled: enabled)
                        .padding(.top, 22)
                }
                StatsPanel {
                    BoxButtonRow(row: BoxRow(title: showAll ? "Show favourites only"
                                                            : "All \(TransitionCatalog.all.count) transitions")) {
                        query = ""
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { showAll.toggle() }
                    }
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(theme.background.ignoresSafeArea())
        .sheet(isPresented: $showSwipe) {
            TransitionSwipeView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        .onChange(of: disabledRaw) { _ in
            bleManager.applyTransitionPrefs()
        }
        .onChange(of: randomSpeed) { _ in
            bleManager.applyTransitionSpeeds()
        }
        // Previews go from the current song's cover (A) to the next queued song's (B). The samples
        // show until those are ready; a song change while the picker is open re-reads both.
        .onAppear { refreshPreviewCovers(opening: true) }
        .onChange(of: bleManager.boardFrame) { _ in refreshPreviewCovers(opening: false) }
        .onChange(of: bleManager.currentAlbumArt) { _ in refreshPreviewCovers(opening: false) }
    }

    private func refreshPreviewCovers(opening: Bool) {
        TransitionPreviewStore.shared.refreshCovers(
            boardFrame: bleManager.boardFrame,
            albumArt: bleManager.currentAlbumArt,
            opening: opening
        )
    }

    private func favourites(enabled: Int) -> some View {
        let off = TransitionPrefs.disabledSet(from: disabledRaw)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Favourites")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(Self.favouriteIDs.compactMap { TransitionCatalog.info(id: $0) }) { info in
                    tile(info, on: !off.contains(info.id))
                }
            }
            Text("Your box picks from the \(enabled) switched on. Tap one to switch it on or off.")
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Header and filter

    /// "Transition" on the left, "Done" on the right (Figma).
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Transitions")
                .themeText(.sheetTitle)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Text("Done")
                    .themeText(.rowValue)
                    .foregroundStyle(theme.ink)
                    .frame(minWidth: 44 * ui, minHeight: 44 * ui, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ThemedPressStyle())
        }
        .padding(.top, 12)
    }

    /// On · N / All N / Shuffle. Picking Shuffle opens the swipe deck and leaves the filter as it was.
    private func filterControl(enabled: Int) -> some View {
        BoxSegmented(
            selection: Binding<Filter>(
                get: { listFilter },
                set: { picked in
                    if picked == .shuffle {
                        showSwipe = true
                    } else {
                        listFilter = picked
                    }
                }
            ),
            options: [
                (Filter.on, "On \u{00B7} \(enabled)"),
                (Filter.all, "All \(TransitionCatalog.all.count)"),
                (Filter.shuffle, "One by one"),
            ]
        )
        .accessibilityHint("One by one shows every transition on its own card, to keep or switch off")
    }

    // MARK: - Search

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searching: Bool { !trimmedQuery.isEmpty }

    /// Every word typed must appear in the name, the description, its group's name, or be "quick".
    private func matchesQuery(_ info: TransitionInfo) -> Bool {
        let group = TransitionCatalog.groups.first { $0.ids.contains(info.id) }?.name ?? ""
        let haystack = [info.name, info.blurb, group, info.quick ? "quick" : ""].joined(separator: " ")
        return trimmedQuery.split(separator: " ").allSatisfy {
            haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14 * ui, weight: .semibold))
                .foregroundStyle(theme.inkFaint)
                .accessibilityHidden(true)
            TextField("Search transitions", text: $query)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12 * ui, weight: .bold))
                        .foregroundStyle(theme.inkFaint)
                        .frame(width: 44 * ui, height: 44 * ui)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .padding(.trailing, -10)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44 * ui)
        .background(RoundedRectangle(cornerRadius: 3).fill(theme.artSurface))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(theme.ink.opacity(searchFocused ? 0.5 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    // MARK: - Grid

    private func shown(off: Set<Int>) -> [TransitionInfo] {
        TransitionCatalog.all.filter { info in
            (listFilter != .on || !off.contains(info.id)) && (!searching || matchesQuery(info))
        }
    }

    @ViewBuilder
    private func grid(enabled: Int) -> some View {
        let off = TransitionPrefs.disabledSet(from: disabledRaw)
        let items = shown(off: off)
        if items.isEmpty {
            Text(emptyMessage(enabled: enabled))
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
        } else {
            if searching {
                Text("\(items.count) match\(items.count == 1 ? "" : "es")")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                    .padding(.bottom, 10)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(items) { info in
                    tile(info, on: !off.contains(info.id))
                }
            }
        }
    }

    private func emptyMessage(enabled: Int) -> String {
        if searching { return "No transitions match \u{201C}\(trimmedQuery)\u{201D}." }
        if enabled == 0 { return "None switched on: new covers appear at once, with no transition. Pick All to switch some on." }
        return "Nothing to show."
    }

    private func tile(_ info: TransitionInfo, on: Bool) -> some View {
        let pct = speedPercent(info.id)
        let hint = on ? "Switches it off. Hold for its speed." : "Switches it on. Hold for its speed."
        return Button {
            toggle(info.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(
                        LoopingTransitionPreview(id: info.id, duration: info.duration,
                                                 speed: Double(pct) / 100)
                            .opacity(on ? 1 : 0.35)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
                    .overlay(alignment: .topTrailing) {
                        if on {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(theme.primaryFill)
                                .frame(width: 18 * ui, height: 18 * ui)
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10 * ui, weight: .heavy))
                                        .foregroundStyle(theme.onPrimary)
                                )
                                .padding(6)
                                .transition(.opacity)
                        }
                    }
                HStack(spacing: 4) {
                    Text(info.name)
                        .themeText(.footnote)
                        .foregroundStyle(on ? theme.ink : theme.inkFaint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if pct != TransitionSpeeds.normal {
                        Text(TransitionSpeeds.label(pct))
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.inkFaint)
                            .layoutPriority(1)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityLabel(info.name)
        .accessibilityValue(on ? Text("On") : Text("Off"))
        .accessibilityHint(hint)
        .contextMenu { speedMenu(info) }
    }

    private func toggle(_ id: Int) {
        var off = TransitionPrefs.disabledSet(from: disabledRaw)
        if off.contains(id) { off.remove(id) } else { off.insert(id) }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            disabledRaw = TransitionPrefs.raw(from: off)
        }
    }

    /// Held tile: this transition's own speed on the board (BLE_PROTOCOL 1.14).
    @ViewBuilder
    private func speedMenu(_ info: TransitionInfo) -> some View {
        let current = speedPercent(info.id)
        Section {
            ForEach(speedChoices, id: \.self) { pct in
                Button {
                    setSpeed(info.id, pct)
                    bleManager.applyTransitionSpeeds()
                } label: {
                    if pct == current {
                        Label(speedChoiceTitle(pct), systemImage: "checkmark")
                    } else {
                        Text(speedChoiceTitle(pct))
                    }
                }
            }
        } header: {
            Text(info.name + " speed")
        }
    }

    private func speedChoiceTitle(_ pct: Int) -> String {
        if pct == TransitionSpeeds.normal { return randomSpeed ? "Random" : "Normal (1x)" }
        return TransitionSpeeds.label(pct)
    }

    private func speedPercent(_ id: Int) -> Int {
        TransitionSpeeds.parse(speedsRaw)[id] ?? TransitionSpeeds.normal
    }

    private func setSpeed(_ id: Int, _ percent: Int) {
        var speeds = TransitionSpeeds.parse(speedsRaw)
        speeds[id] = percent
        speedsRaw = TransitionSpeeds.raw(from: speeds)
    }

    // MARK: - Speed

    /// SPEED eyebrow with the current mode on the right, then Slow / Normal / Fast / Random for every
    /// transition at once. Random plays each one at 0.4x-1.3x; per-tile speeds (hold a tile) still
    /// work, and then no mode is highlighted.
    private var speedSection: some View {
        let current = TransitionSpeeds.mode(speedsRaw: speedsRaw, random: randomSpeed)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Speed")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
                Spacer()
                Text(current?.title ?? "Custom")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.ink)
            }
            .accessibilityElement(children: .combine)
            BoxSegmented(
                selection: Binding<TransitionSpeeds.Mode?>(
                    get: { current },
                    set: { mode in
                        guard let mode else { return }
                        let s = TransitionSpeeds.settings(for: mode)
                        speedsRaw = s.raw
                        if randomSpeed != s.random {
                            randomSpeed = s.random  // its onChange sends the speeds
                        } else {
                            bleManager.applyTransitionSpeeds()
                        }
                    }
                ),
                options: [TransitionSpeeds.Mode.slow, .normal, .fast, .random].map { (Optional($0), $0.title) }
            )
            Text(speedModeNote(current))
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            if bleManager.isConnected && !bleManager.boardSupportsSpeeds {
                Text("This display's firmware is older than BLE protocol 1.14, so it ignores speeds. Flash the new firmware to use them.")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func speedModeNote(_ mode: TransitionSpeeds.Mode?) -> String {
        switch mode {
        case .random?: return "Each time, between 0.4x and 1.3x. New songs always play fast."
        case .slow?: return "Every transition at 0.5x, new songs too."
        case .normal?: return "Every transition at normal speed. New songs always play fast."
        case .fast?: return "Every transition at 1.3x, the fastest."
        case nil: return "Custom: some transitions have their own speed (hold a tile). Pick one to reset them all."
        }
    }

    // MARK: - Swipe link

    /// Footnote that opens the swipe deck (Figma: "... Swipe through all 107 to choose which are on ›").
    private var swipeLink: some View {
        Button { showSwipe = true } label: {
            (Text("Tap a tile to switch it on or off, hold it for its speed. ")
                .foregroundColor(theme.inkSoft)
             + Text("Swipe through all \(TransitionCatalog.all.count) to choose which are on \u{203A}")
                .foregroundColor(theme.ink))
                .themeText(.footnote)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Swipe through all \(TransitionCatalog.all.count) transitions")
        .accessibilityHint("Shows each transition on its own card. Swipe right to keep it, left to switch it off.")
    }

    // MARK: - More

    /// Bulk shortcuts, groups and reset, folded under one small "More" label.
    private var moreSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { showMore.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("More")
                        .themeText(.eyebrow)
                        .foregroundStyle(theme.inkFaint)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10 * ui, weight: .bold))
                        .foregroundStyle(theme.inkFaint)
                        .rotationEffect(.degrees(showMore ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44 * ui, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More options")
            .accessibilityValue(showMore ? Text("Shown") : Text("Hidden"))

            if showMore {
                VStack(alignment: .leading, spacing: 18) {
                    panel {
                        actionRow("All on") { disabledRaw = "" }
                        divider
                        actionRow("All off") {
                            disabledRaw = TransitionPrefs.raw(from: Set(TransitionCatalog.all.map(\.id)))
                        }
                        divider
                        actionRow("Quick only") {
                            disabledRaw = TransitionPrefs.raw(from: Set(TransitionCatalog.all.filter { !$0.quick }.map(\.id)))
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Groups")
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.inkFaint)
                        panel {
                            ForEach(Array(TransitionCatalog.groups.enumerated()), id: \.element.id) { i, group in
                                if i > 0 { divider }
                                groupRow(group)
                            }
                        }
                    }
                    resetRow
                    Text("Previews are drawn by the display's own transition code, so they show the real effect; only their speed is estimated. They go from the current song's cover to the next one in your queue (sample covers when either is missing). \u{201C}Quick only\u{201D} keeps new songs fast.")
                        .themeText(.footnote)
                        .foregroundStyle(theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 3).fill(theme.artSurface))
    }

    private var divider: some View {
        Rectangle().fill(theme.rule).frame(height: 1).padding(.leading, 14)
    }

    private func actionRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.row)
                .foregroundStyle(theme.ink)
                .frame(maxWidth: .infinity, minHeight: 48 * ui, alignment: .leading)
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }

    /// Group name and count, "Only these" (everything else off) and all on / all off for the group.
    private func groupRow(_ group: TransitionCatalog.Group) -> some View {
        let off = TransitionPrefs.disabledSet(from: disabledRaw)
        let onCount = group.ids.filter { !off.contains($0) }.count
        let allOn = onCount == group.ids.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                    .themeText(.rowValue)
                    .foregroundStyle(theme.ink)
                Text("\(onCount) of \(group.ids.count) on")
                    .themeText(.eyebrow)
                    .foregroundStyle(theme.inkFaint)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            smallAction("Only these") {
                let outside = Set(TransitionCatalog.all.map(\.id)).subtracting(group.ids)
                disabledRaw = TransitionPrefs.raw(from: outside)
            }
            smallAction(allOn ? "All off" : "All on") {
                var next = off
                if allOn { group.ids.forEach { next.insert($0) } } else { group.ids.forEach { next.remove($0) } }
                disabledRaw = TransitionPrefs.raw(from: next)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func smallAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .themeText(.footnote)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 8)
                .frame(minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
    }

    /// Puts every transition back to how it came: all switched on, every speed normal (random
    /// speed back to its default), and the swipe deck's preview speed back to 1x. Asks first.
    private var resetRow: some View {
        Button { confirmReset = true } label: {
            Text("Reset all transitions")
                .themeText(.rowValue)
                .foregroundStyle(theme.destructive)
                .frame(minHeight: 44 * ui)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .confirmationDialog("Reset all transitions?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { resetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every transition is switched back on and every speed goes back to normal. Your swipes and custom speeds are cleared.")
        }
    }

    private func resetAll() {
        let listChanges = !disabledRaw.isEmpty
        speedsRaw = ""
        swipePreviewSpeedsRaw = "1"
        randomSpeed = TransitionSpeeds.randomDefault
        disabledRaw = ""
        // A changed list sends itself (onChange, which also sends the speeds); otherwise send the
        // speeds here, once.
        if !listChanges { bleManager.applyTransitionSpeeds() }
    }
}
