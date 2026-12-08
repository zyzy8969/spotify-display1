import SwiftUI

/// Your box > Stats (Figma "the box", 2026-12-04): "< Box", a big title, three all-time tiles, where this
/// session's songs came from, the last cover's timings, the all-time totals and a red reset.
struct LifetimeStatsView: View {
    @ObservedObject var bleManager: BLEManager
    @ObservedObject var spotifyManager: SpotifyManager

    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.uiScale) private var ui

    var body: some View {
        let s = bleManager.lifetime
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(backTitle: "Settings", title: theme.id.text(.stats)) { dismiss() }
                PageColumns(minColumn: 300 * ui) {
                StatsTileRow(items: [
                    StatsTileItem(value: s.averageCachedMs.map(StatsFormat.seconds) ?? StatsFormat.none,
                                  caption: "Avg saved"),
                    StatsTileItem(value: s.averageFreshMs.map(StatsFormat.seconds) ?? StatsFormat.none,
                                  caption: "Avg new"),
                    StatsTileItem(value: s.hitRate.map { "\(Int(($0 * 100).rounded()))%" } ?? StatsFormat.none,
                                  caption: "From card")
                ])
                .padding(.top, 16)
                SongSourceSummary(entries: bleManager.transferLog)
                    .padding(.top, 28)
                if let link = bleManager.linkSummary {
                    Text(link)
                        .themeText(.mono)
                        .foregroundStyle(theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
                LastTimeStats(entry: s.last)
                    .padding(.top, 28)
                AllTimeStats(bleManager: bleManager)
                    .padding(.top, 28)
                }
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .bouncesOnlyWhenNeeded()
        .background(theme.background.ignoresSafeArea())
    }
}

// MARK: - Page pieces

/// Top of a sub-page, one row (owner, 2026-12-08, so the content starts higher everywhere): a back link
/// ("< Settings", or a bare "Live") on the left, the page's title, and an optional trailing word ("Done").
/// Both links close the page.
struct StatsSubpageHeader: View {
    @Environment(\.uiScale) private var ui
    let backTitle: String
    let title: String
    var showsChevron = true
    var trailingTitle: String? = nil
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .subheadline) private var chevronSize: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    HStack(spacing: 4) {
                        if showsChevron {
                            GlyphIcon(glyph: .chevronLeft, color: theme.backTint, size: chevronSize)
                        }
                        Text(backTitle)
                            .themeText(.headerLink)
                            .foregroundStyle(theme.headerLink)
                    }
                    .frame(minWidth: 44 * ui, minHeight: 44 * ui, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                .accessibilityLabel("Back to \(backTitle)")
                Spacer(minLength: 8)
                Text(title)
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let trailingTitle {
                    Button(action: onClose) {
                        Text(trailingTitle)
                            .themeText(.headerLink)
                            .foregroundStyle(theme.headerLink)
                            .frame(minWidth: 44 * ui, minHeight: 44 * ui, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ThemedPressStyle())
                }
            }
        }
        .padding(.top, 4)
    }
}

/// A flat square panel (`artSurface`, 3 pt corners) that rows sit on.
struct StatsPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
    }
}

/// The 1 pt line between two rows of a panel, in the page colour (rows read as separate blocks).
struct StatsPanelRule: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.background)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Label on the left, value on the right, one panel row.
struct StatsPanelRow: View {
    let label: String
    let value: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .themeText(.row)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            Text(value)
                .themeText(.rowValue)
                .monospacedDigit()
                .foregroundStyle(theme.inkSoft)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// Small mono caps label above a panel ("ALL TIME").
struct StatsEyebrow: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text)
            .themeText(.eyebrow)
            .foregroundStyle(theme.inkFaint)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StatsTileItem: Identifiable {
    var id: String { caption }
    let value: String
    let caption: String
}

/// Three square tiles: a big mono number over a mono caps caption. Stacks under very large text.
struct StatsTileRow: View {
    let items: [StatsTileItem]
    var spacing: CGFloat = 6

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) { tiles }
            VStack(spacing: spacing) { tiles }
        }
    }

    private var tiles: some View {
        ForEach(items) { item in
            StatsTile(value: item.value, caption: item.caption)
        }
    }
}

struct StatsTile: View {
    let value: String
    let caption: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(value)
                .themeText(.statNumber)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .themeText(.statCaption)
                .foregroundStyle(theme.inkFaint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - This session

/// Where this session's songs came from: saved ahead by the queue prefetch (a cache hit on a cover sent
/// before the song started), already on the card from before, or sent when the song started. One
/// stacked bar (white / grey / blue) and a legend with "count · avg s". The app-open / background
/// split the owner asked for (2026-12-03) stays as a faint line under the legend.
struct SongSourceSummary: View {
    @Environment(\.uiScale) private var ui
    let entries: [TransferLogEntry]
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Source: Identifiable {
        let id: String
        let label: String
        let color: Color
        let entries: [TransferLogEntry]
    }

    var body: some View {
        let songs = entries.filter { $0.outcome == "ok" || $0.outcome == "cache hit" }
        let sources = [
            Source(id: "ahead", label: "Saved ahead", color: theme.ink,
                   entries: songs.filter { $0.cacheHit && $0.prefetched == true }),
            Source(id: "card", label: "Already on card", color: theme.inkFaint,
                   entries: songs.filter { $0.cacheHit && $0.prefetched != true }),
            Source(id: "live", label: "Sent live", color: theme.display,
                   entries: songs.filter { !$0.cacheHit })
        ]
        VStack(alignment: .leading, spacing: 0) {
            StatsEyebrow(text: songs.isEmpty ? "This session" : "Last \(songs.count) songs this session")
            if songs.isEmpty {
                Text("Nothing yet. Songs you play while the app is open are counted here.")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            } else {
                bar(sources, total: songs.count)
                    .padding(.top, 10)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sources) { source in
                        legendRow(source)
                    }
                }
                .padding(.top, 8)
                Text(backgroundLine(sources))
                    .themeText(.mono)
                    .foregroundStyle(theme.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
    }

    private func bar(_ sources: [Source], total: Int) -> some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(sources) { source in
                    Rectangle()
                        .fill(source.color)
                        .frame(width: geo.size.width * CGFloat(source.entries.count) / CGFloat(max(1, total)))
                }
            }
        }
        .frame(height: 10 * ui)
        .background(theme.artSurface)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: sources.map(\.entries.count))
        .accessibilityHidden(true)
    }

    private func legendRow(_ source: Source) -> some View {
        let avg = SessionStats.averageMs(source.entries)
        let value = "\(source.entries.count) \u{00B7} " + (avg.map(StatsFormat.seconds) ?? StatsFormat.none)
        return HStack(alignment: .center, spacing: 10) {
            Rectangle()
                .fill(source.color)
                .frame(width: 9 * ui, height: 9 * ui)
                .accessibilityHidden(true)
            Text(source.label)
                .themeText(.rowValue)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            Text(value)
                .themeText(.statCaption)
                .monospacedDigit()
                .foregroundStyle(theme.ink)
        }
        .frame(minHeight: 28 * ui)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(source.label): \(source.entries.count)"
                + (avg.map { ", average \(StatsFormat.spoken($0)) seconds" } ?? "")
        )
    }

    /// "In the background: 2 saved ahead · 0 on card · 1 live".
    private func backgroundLine(_ sources: [Source]) -> String {
        let parts = sources.map { source -> String in
            let bg = source.entries.filter { $0.background == true }.count
            switch source.id {
            case "ahead": return "\(bg) saved ahead"
            case "card": return "\(bg) on card"
            default: return "\(bg) live"
            }
        }
        return "In the background: " + parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - All time

/// All-time totals saved on the phone (`BLEManager.lifetime`) and the red reset under them.
/// Figma's "Sent over Bluetooth" is a byte total the app does not keep; the count of covers sent
/// new is shown instead.
struct AllTimeStats: View {
    @Environment(\.uiScale) private var ui
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @State private var confirmReset = false

    private struct Line: Identifiable {
        let id: String
        let value: String
    }

    var body: some View {
        let s = bleManager.lifetime
        VStack(alignment: .leading, spacing: 0) {
            StatsEyebrow(text: "All time")
                .padding(.bottom, 10)
            if s.covers == 0 && s.photos == 0 {
                Text("Nothing yet. Covers you play are counted here from now on.")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let rows = lines(s)
                StatsPanel {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 { StatsPanelRule() }
                        StatsPanelRow(label: item.element.id, value: item.element.value)
                    }
                }
                Button {
                    confirmReset = true
                } label: {
                    Text("Reset all-time stats")
                        .themeText(.rowValue)
                        .foregroundStyle(theme.destructive)
                        .frame(minHeight: 44 * ui)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThemedPressStyle())
                .padding(.top, 14)
                .confirmationDialog("Reset all-time stats?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive) { bleManager.resetLifetimeStats() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This clears the totals saved on this phone. Covers on your box are not affected.")
                }
            }
        }
    }

    private func lines(_ s: LifetimeStats) -> [Line] {
        var out = [
            Line(id: "Songs shown", value: s.covers.formatted()),
            Line(id: "Sent over Bluetooth", value: "\(s.freshCovers.formatted()) covers"),
            Line(id: "From the card", value: s.cachedCovers.formatted())
        ]
        if let ms = s.fastestFreshMs { out.append(Line(id: "Fastest new cover", value: StatsFormat.seconds(ms))) }
        if s.photos > 0 { out.append(Line(id: "Photos shown", value: s.photos.formatted())) }
        if let fav = s.favouriteTransition {
            out.append(Line(id: "Most drawn transition", value: "\(fav.name) \u{00D7}\(fav.count)"))
        }
        if let first = s.firstRecorded {
            out.append(Line(id: "Counting since", value: first.formatted(date: .abbreviated, time: .omitted)))
        }
        return out
    }
}

// MARK: - Last cover

/// The most recent cover (saved with the totals, so it is there after a relaunch too): how long it
/// took, when, and its time split per phase. Not in the Figma frame; kept so nothing the page showed
/// before is lost.
struct LastTimeStats: View {
    let entry: TransferLogEntry?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatsEyebrow(text: theme.id.text(.lastTime))
                .padding(.bottom, 10)
            if let entry {
                StatsPanel {
                    HStack(alignment: .center, spacing: 10) {
                        TransferBadge(entry: entry)
                        Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .themeText(.rowValue)
                            .foregroundStyle(theme.inkSoft)
                        Spacer(minLength: 8)
                        Text(StatsFormat.seconds(entry.totalMs))
                            .themeText(.statNumber)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "Last time, \(TransferBadge.spoken(entry)), \(StatsFormat.spoken(entry.totalMs)) seconds"
                    )
                    StatsPanelRule()
                    PhaseBreakdown(entry: entry)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                }
            } else {
                Text(theme.id.text(.nothingYet))
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
            }
        }
    }
}

struct PhaseRow: Identifiable {
    let id: Int
    let name: String
    let ms: Int
}

/// Where the time went for one transfer: a name, a mono value and a thin square bar per phase.
struct PhaseBreakdown: View {
    let entry: TransferLogEntry
    @Environment(\.theme) private var theme

    var body: some View {
        let rows = makeRows()
        let slowest = max(1, rows.map(\.ms).max() ?? 1)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                BarPhaseRow(row: row, fraction: CGFloat(row.ms) / CGFloat(slowest))
            }
        }
    }

    private func makeRows() -> [PhaseRow] {
        var rows: [PhaseRow] = []
        func add(_ index: Int, _ key: CopyKey, _ ms: Int?) {
            guard let ms, ms > 0 else { return }
            rows.append(PhaseRow(id: index, name: theme.id.text(key), ms: ms))
        }
        add(0, .phaseLookup, entry.cacheCheckMs)
        add(1, .phaseDownload, entry.downloadMs)
        add(2, .phaseConvert, entry.convertMs)
        add(3, .phaseSend, entry.uploadMs)
        // Time not covered by a recorded phase (e.g. waiting for the display to confirm a cache
        // render). Download runs alongside the cache lookup, so it already covers that time.
        let covered = entry.cacheHit
            ? entry.cacheCheckMs
            : (entry.downloadMs ?? entry.cacheCheckMs) + (entry.convertMs ?? 0) + (entry.uploadMs ?? 0)
        let other = entry.totalMs - covered
        if other > 50 {
            add(4, .phaseOther, other)
        }
        return rows
    }
}

struct BarPhaseRow: View {
    let row: PhaseRow
    let fraction: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name)
                    .themeText(.phaseName)
                    .foregroundStyle(theme.inkSoft)
                Spacer()
                Text(StatsFormat.seconds(row.ms))
                    .themeText(.phaseValue)
                    .foregroundStyle(theme.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(theme.rule)
                    Rectangle().fill(theme.ink).frame(width: geo.size.width * max(0.03, min(1, fraction)))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(StatsFormat.spoken(row.ms)) seconds")
    }
}

// MARK: - Transfers (history)

/// Live > Last transfers > All: every transfer since the app was opened, newest first. The log keeps
/// no song name or cover, so each row is named by its time (and Photo / GIF); the figures are the
/// ones the log has (time, size, KB/s, phases).
struct FullCacheHistoryView: View {
    @ObservedObject var bleManager: BLEManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        let entries = bleManager.transferLog
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StatsSubpageHeader(
                    backTitle: "Live",
                    title: "Transfers",
                    showsChevron: false,
                    trailingTitle: "Done"
                ) { dismiss() }
                StatsEyebrow(text: "Since the app opened \u{00B7} \(entries.count) kept")
                    .padding(.top, 6)
                    .padding(.bottom, 12)
                if entries.isEmpty {
                    Text(theme.id.text(.nothingYet))
                        .themeText(.footnote)
                        .foregroundStyle(theme.inkSoft)
                } else {
                    let newestFirst = Array(entries.reversed())
                    StatsPanel {
                        ForEach(Array(newestFirst.enumerated()), id: \.element.id) { item in
                            if item.offset > 0 { StatsPanelRule() }
                            TransferHistoryRow(entry: item.element)
                        }
                    }
                }
            }
            .padding(.horizontal, theme.margin)
            .padding(.bottom, 32)
        }
        .background(theme.background.ignoresSafeArea())
    }
}

/// One Transfers row: name (time), a mono "1.8 S · 62 KB" line, the phases under it, a badge.
struct TransferHistoryRow: View {
    let entry: TransferLogEntry
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            TransferThumb(entry: entry, side: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(TransferText.title(entry))
                    .themeText(.rowValue)
                    .foregroundStyle(theme.ink)
                Text(TransferText.summary(entry))
                    .themeText(.statCaption)
                    .monospacedDigit()
                    .foregroundStyle(theme.inkFaint)
                let detail = TransferText.detail(entry)
                if !detail.isEmpty {
                    Text(detail)
                        .themeText(.statCaption)
                        .foregroundStyle(theme.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            TransferBadge(entry: entry)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(TransferBadge.spoken(entry)) at \(TransferText.title(entry)), \(StatsFormat.spoken(entry.totalMs)) seconds"
        )
    }
}

/// Small square outlined badge: NEW (sent over Bluetooth), HIT (from the card, green), AHEAD (saved
/// ahead by the queue prefetch), FAIL (red). The log only records finished transfers today, so FAIL
/// shows only for an outcome the app does not know.
struct TransferBadge: View {
    let entry: TransferLogEntry
    @Environment(\.theme) private var theme

    enum Kind { case new, hit, ahead, fail }

    static func kind(_ entry: TransferLogEntry) -> Kind {
        switch entry.outcome {
        case "ok", "cache hit", "photo", "gif":
            if !entry.cacheHit { return .new }
            return entry.prefetched == true ? .ahead : .hit
        default:
            return .fail
        }
    }

    static func spoken(_ entry: TransferLogEntry) -> String {
        switch kind(entry) {
        case .new: return "Sent new"
        case .hit: return "From the card"
        case .ahead: return "Saved ahead"
        case .fail: return "Failed"
        }
    }

    var body: some View {
        let look = style
        Text(look.word)
            .themeText(.eyebrow)
            .foregroundStyle(look.color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(look.color, lineWidth: 1))
            .accessibilityLabel(Self.spoken(entry))
    }

    private var style: (word: String, color: Color) {
        switch Self.kind(entry) {
        case .new: return ("New", theme.ink)
        case .hit: return ("Hit", theme.spotify)
        case .ahead: return ("Ahead", theme.inkSoft)
        case .fail: return ("Fail", theme.destructive)
        }
    }
}

/// Words for a transfer row, from what `TransferLogEntry` keeps.
enum TransferText {
    private static let timeFormatter: DateFormatter = {
        // Follows the person's 12/24-hour setting and locale.
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    static func time(_ entry: TransferLogEntry) -> String {
        timeFormatter.string(from: entry.timestamp)
    }

    /// "18:02:11", or "Photo · 18:02:11" / "GIF · 18:02:11".
    static func title(_ entry: TransferLogEntry) -> String {
        switch entry.outcome {
        case "photo": return "Photo \u{00B7} \(time(entry))"
        case "gif": return "GIF \u{00B7} \(time(entry))"
        default: return time(entry)
        }
    }

    /// "1.8 s · 62 KB · 68 KB/s".
    static func summary(_ entry: TransferLogEntry) -> String {
        var parts = [StatsFormat.seconds(entry.totalMs)]
        if let bytes = entry.bytes, bytes > 0 {
            parts.append("\(Int((Double(bytes) / 1024).rounded())) KB")
        }
        if let rate = entry.kbPerSecond {
            parts.append("\(Int(rate.rounded())) KB/s")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// Phases and tags: "dl 0.4s · cv 0.1s · ble 1.2s · bg · pixel dissolve".
    static func detail(_ entry: TransferLogEntry) -> String {
        var parts: [String] = []
        if entry.cacheHit {
            parts.append("lookup \(StatsFormat.short(entry.cacheCheckMs))")
        } else {
            if let dl = entry.downloadMs { parts.append("dl \(StatsFormat.short(dl))") }
            if let cv = entry.convertMs { parts.append("cv \(StatsFormat.short(cv))") }
            if let ul = entry.uploadMs { parts.append("ble \(StatsFormat.short(ul))") }
        }
        if entry.background == true { parts.append("bg") }
        if let name = entry.transitionName, !name.isEmpty { parts.append(name) }
        if TransferBadge.kind(entry) == .fail { parts.append(entry.outcome) }
        return parts.joined(separator: " \u{00B7} ")
    }
}

enum StatsFormat {
    static let none = "\u{2014}"

    /// "0.3 s" (the Figma tiles and rows).
    static func seconds(_ ms: Int) -> String {
        String(format: "%.1f s", Double(ms) / 1000.0)
    }

    static func short(_ ms: Int) -> String {
        String(format: "%.1fs", Double(ms) / 1000.0)
    }

    static func spoken(_ ms: Int) -> String {
        String(format: "%.1f", Double(ms) / 1000.0)
    }
}
