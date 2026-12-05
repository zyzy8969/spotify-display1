import SwiftUI

/// Nerd mode's area under the compact player's progress line (Figma "the box", Live column): three
/// session tiles, the LIVE key / value block and the last three transfers are pinned at the top and do
/// not scroll; under them the session log (every BLE / transfer line since the app was opened,
/// `BLEManager.eventLog`, newest at the bottom) scrolls on its own in a bordered mono panel. It follows
/// new lines while the person is at the bottom and stays put when they have scrolled up (a "newest"
/// chip takes them back down). The caller provides the side margins and the smaller text
/// (`themeTextScale`).
struct NerdLogView: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager
    /// Nerd mode is showing this (it stays in the tree, collapsed, in normal mode).
    var active = true

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The log keeps scrolling to each new line (owner, 2026-11-23: "scroll constantly"). Only the
    /// person dragging it upward stops that; reaching the bottom again (or "newest") resumes it. It
    /// used to follow the bottom row's appear / disappear, which also fired while the log was
    /// collapsed in normal mode or lines arrived faster than the scroll, so it stopped on its own.
    @State private var following = true
    /// The bottom row is on screen.
    @State private var bottomVisible = true
    /// The Transfers page (from "All" beside "Last transfers").
    @State private var showFullHistory = false
    /// The whole session log on its own page (owner, 2026-12-04: "a way to expand session log like
    /// how u can for last transfers").
    @State private var showFullLog = false

    private static let bottomID = "nerd-log-bottom"

    var body: some View {
        let lines = bleManager.eventLog
        let entries = bleManager.transferLog
        VStack(alignment: .leading, spacing: 0) {
            // Starts right under the progress line (no gap, no divider above it).
            StatsTileRow(items: [
                StatsTileItem(
                    value: SessionStats.averageMs(entries, cacheHit: true).map(StatsFormat.seconds) ?? StatsFormat.none,
                    caption: "Avg cached"
                ),
                StatsTileItem(
                    value: SessionStats.averageMs(entries, cacheHit: false).map(StatsFormat.seconds) ?? StatsFormat.none,
                    caption: "Avg new"
                ),
                StatsTileItem(
                    value: bleManager.sdCacheEntryCount.map { $0.formatted() } ?? StatsFormat.none,
                    caption: "On SD"
                )
            ])
            LiveDetails(bleManager: bleManager, spotifyManager: spotifyManager)
                .padding(.top, 12)
            CacheHistory(entries: entries) {
                showFullHistory = true
            }
            .padding(.top, 12)
            HStack(alignment: .center, spacing: 8) {
                StatsEyebrow(text: theme.id.text(.sessionLog))
                Spacer(minLength: 8)
                if !lines.isEmpty {
                    Button { showFullLog = true } label: {
                        Text("All \u{203A}")
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.headerLink)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .padding(.vertical, -14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("See the whole session log")
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 6)
            log(lines)
        }
        .sheet(isPresented: $showFullHistory) {
            FullCacheHistoryView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
        .sheet(isPresented: $showFullLog) {
            FullSessionLogView(bleManager: bleManager)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
        }
    }

    private func log(_ lines: [LogLine]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if lines.isEmpty {
                        Text(theme.id.text(.waitingForActivity))
                            .themeText(.mono)
                            .foregroundStyle(theme.inkFaint)
                    }
                    ForEach(lines) { line in
                        SessionLogRow(line: line)
                            .id(line.id)
                    }
                    Color.clear
                        .frame(height: 16)
                        .id(Self.bottomID)
                        .onAppear {
                            bottomVisible = true
                            following = true  // scrolled back down: follow again
                        }
                        .onDisappear { bottomVisible = false }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .textSelection(.enabled)
            }
            // Finger moving down = scrolling up to older lines: stop following. A drag that ends with
            // the bottom row still in view keeps following.
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        if value.translation.height > 8 { following = false }
                    }
                    .onEnded { _ in
                        if bottomVisible { following = true }
                    }
            )
            .overlay(alignment: .bottomTrailing) {
                if !following && !lines.isEmpty {
                    newestButton(proxy)
                        .transition(.opacity)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: theme.buttonCornerRadius)
                    .strokeBorder(theme.rule, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .onChange(of: lines.last?.id) { _ in
                guard following, active else { return }
                if reduceMotion {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
            }
            .onAppear {
                // Next turn: the lazy rows need one layout pass before they can be scrolled to.
                DispatchQueue.main.async {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            .onChange(of: active) { on in
                // Entering nerd mode: start at the newest line, following.
                guard on else { return }
                following = true
                DispatchQueue.main.async {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
        }
    }

    /// Square "↓ NEWEST" chip in the primary colours, inside the log panel's corner.
    private func newestButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            following = true
            if reduceMotion {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            } else {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 9, weight: .bold))
                Text(theme.id.text(.newestLine))
                    .themeText(.eyebrow)
                    .lineLimit(1)
            }
            .foregroundStyle(theme.onPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 2).fill(theme.primaryFill))
            .frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .padding(.trailing, 8)
        .padding(.bottom, 8)
        .accessibilityLabel("Scroll to the newest log line")
    }
}

/// One session-log line: time on the left (faint), the event on the right. Bluetooth sends and
/// replies are blue, errors red, everything else grey. The line's own text says "tx" / "rx" / "error"
/// too, so nothing relies on colour alone.
struct SessionLogRow: View {
    let line: LogLine
    @Environment(\.theme) private var theme

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.timeFormatter.string(from: line.date))
                .themeText(.mono)
                .foregroundStyle(theme.inkFaint)
            Text(line.text)
                .themeText(.mono)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 1.5)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch line.kind {
        case .error: return theme.destructive
        case .tx, .rx: return theme.display
        case .info, .transition: return theme.inkSoft
        }
    }
}

// MARK: - Live details

/// What the box is doing right now: mono caps labels, mono values (Figma LIVE block). The averages and
/// the SD count are in the tiles above; the history and totals are on Your box > Stats.
struct LiveDetails: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager
    @Environment(\.theme) private var theme
    /// Label column; values start after it, well clear of the labels.
    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 66
    /// A point under the other mono text, bold (owner, 2026-12-04: "a little smaller and bold").
    @ScaledMetric(relativeTo: .caption2) private var detailSize: CGFloat = 10

    private struct Row: Identifiable {
        let id: String
        let label: String
        let value: String
        var color: Color? = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.label.uppercased())
                        .font(.system(size: detailSize, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(theme.inkFaint)
                        .lineLimit(1)
                        .frame(width: labelWidth, alignment: .leading)
                    // One line each, so the block never changes height (it is pinned above the log).
                    Text(row.value)
                        .font(.system(size: detailSize, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(row.color ?? theme.inkSoft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The same rows every time (a dash when there is nothing yet), so the block keeps one size.
    private var rows: [Row] {
        let entries = bleManager.transferLog
        let hits = entries.filter { $0.cacheHit }.count
        let error = spotifyManager.lastError.flatMap { $0.isEmpty ? nil : $0 }
        let none = StatsFormat.none
        return [
            // Blue while a cover is on its way over Bluetooth.
            Row(
                id: "live",
                label: "Live",
                value: bleManager.currentLivePhase ?? "idle",
                color: bleManager.isTransferring ? theme.display : nil
            ),
            Row(
                id: "progress",
                label: "Progress",
                value: bleManager.isTransferring ? "\(Int((bleManager.transferProgress * 100).rounded()))%" : none
            ),
            Row(id: "ack", label: "Ack", value: bleManager.boardAckStatus ?? none),
            Row(id: "last", label: "Last", value: bleManager.lastTransferResult ?? none),
            // A Spotify error takes this row's place (in red) rather than adding a row.
            Row(
                id: "spotify",
                label: error == nil ? "Spotify" : "Error",
                value: error ?? spotifyManager.pollStatus ?? none,
                color: error == nil ? nil : theme.destructive
            ),
            Row(id: "hits", label: "Hits", value: entries.isEmpty ? none : "\(hits) of \(entries.count) cached"),
            Row(id: "board", label: "Board", value: bleManager.statusMessage)
        ]
    }
}

// MARK: - Last transfers

/// Nerd mode: the last few transfers since the app was opened on one panel, each with its NEW / HIT /
/// AHEAD badge, its time and how long it took. "All" opens the Transfers page.
struct CacheHistory: View {
    let entries: [TransferLogEntry]
    var limit = 3
    /// Opens the full history; nil hides the button.
    var onExpand: (() -> Void)? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                StatsEyebrow(text: "Last transfers")
                Spacer(minLength: 8)
                if let onExpand, !entries.isEmpty {
                    Button(action: onExpand) {
                        Text("All \u{203A}")
                            .themeText(.eyebrow)
                            .foregroundStyle(theme.headerLink)
                            // Small label, full 44 pt target (it sits on the eyebrow line).
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .padding(.vertical, -14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                    .accessibilityLabel("See all transfers")
                }
            }
            if entries.isEmpty {
                Text(theme.id.text(.nothingYet))
                    .themeText(.mono)
                    .foregroundStyle(theme.inkFaint)
            } else {
                let recent = Array(entries.suffix(limit).reversed())
                StatsPanel {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { StatsPanelRule() }
                        CompactTransferRow(entry: item.element)
                    }
                }
            }
        }
    }
}

/// Badge, name (time), seconds: one line of the Live column's transfer list.
struct CompactTransferRow: View {
    let entry: TransferLogEntry
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            TransferBadge(entry: entry)
            Text(TransferText.title(entry))
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(StatsFormat.seconds(entry.totalMs))
                .themeText(.statCaption)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(TransferBadge.spoken(entry)) at \(TransferText.title(entry)), \(StatsFormat.spoken(entry.totalMs)) seconds"
        )
    }
}

/// Small read-only helpers over `BLEManager.transferLog` (in memory, last 30 transfers).
enum SessionStats {
    static func averageMs(_ entries: [TransferLogEntry], cacheHit: Bool) -> Int? {
        averageMs(entries.filter { $0.cacheHit == cacheHit })
    }

    /// Mean `totalMs` of all of `entries`, nil when empty.
    static func averageMs(_ entries: [TransferLogEntry]) -> Int? {
        guard !entries.isEmpty else { return nil }
        return entries.reduce(0) { $0 + $1.totalMs } / entries.count
    }

    /// Whole-number percentage of cache hits, nil with no transfers.
    static func hitRatePercent(_ entries: [TransferLogEntry]) -> Int? {
        guard !entries.isEmpty else { return nil }
        let hits = entries.filter { $0.cacheHit }.count
        return Int((Double(hits) / Double(entries.count) * 100).rounded())
    }
}

// MARK: - Whole session log

/// The session log on a page of its own (from "All" beside "Session log"): every kept line, newest at
/// the bottom, opening scrolled to it. Lines can be selected and copied.
struct FullSessionLogView: View {
    @ObservedObject var bleManager: BLEManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    private static let bottomID = "full-log-bottom"

    var body: some View {
        let lines = bleManager.eventLog
        VStack(alignment: .leading, spacing: 0) {
            StatsSubpageHeader(
                backTitle: "Live",
                title: "Session log",
                showsChevron: false,
                trailingTitle: "Done"
            ) { dismiss() }
            .padding(.horizontal, theme.margin)
            StatsEyebrow(text: "Since the app opened \u{00B7} \(lines.count) lines")
                .padding(.horizontal, theme.margin)
                .padding(.top, 6)
                .padding(.bottom, 12)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if lines.isEmpty {
                            Text(theme.id.text(.waitingForActivity))
                                .themeText(.mono)
                                .foregroundStyle(theme.inkFaint)
                        }
                        ForEach(lines) { line in
                            SessionLogRow(line: line)
                                .id(line.id)
                        }
                        Color.clear
                            .frame(height: 24)
                            .id(Self.bottomID)
                    }
                    .padding(.horizontal, theme.margin)
                    .textSelection(.enabled)
                }
                .onAppear {
                    DispatchQueue.main.async {
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                }
            }
        }
        .background(theme.background.ignoresSafeArea())
    }
}
