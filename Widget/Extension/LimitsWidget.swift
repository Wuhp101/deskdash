import Foundation
import SwiftUI
import WidgetKit

// deskdash's limits page as a macOS desktop widget: every meter (Sources/deskdash/Meter.swift) the feeder hands over in
// `WidgetFeed.meters`: Claude's and Codex's windows, and whatever files in ~/.local/state/deskdash/meters/ hold
// (docs/meters.md). An older feeder's feed has only `limits`; without a feed at all, Claude's own file still does
// (~/.local/state/deskdash/limits/claude.json, written by hooks/claude-statusline.sh or hooks/claude-usage.sh). The
// widget is sandboxed; its entitlements allow reading ~/.local/state/deskdash/ and nothing else.

// MARK: model

/// Meters that share a header: a plan's windows (group `claude`), or one provider's file.
struct MeterGroup {
    let key: String
    let name: String
    let plan: String?
    /// The newest report among its meters.
    let updated: Date?
    let readings: [Meter.Reading]
    /// What the small sizes show of it: the meter chosen in the app's Meters tab, else the tightest.
    let lead: Meter.Reading
    let chosen: Bool

    init(_ meters: [Meter], at now: Date, prefs: MeterPrefs = MeterPrefs()) {
        key = meters[0].groupKey
        name = meters[0].name
        plan = meters.lazy.compactMap(\.plan).first
        updated = meters.compactMap(\.updatedAt).max()
        readings = meters.map { $0.reading(at: now) }
        lead = prefs.lead(readings) ?? readings[0]
        chosen = prefs.prefer[key] == lead.meter.id
    }

    /// The meter closest to running out.
    var tightest: Meter.Reading { byTightness[0] }
    var byTightness: [Meter.Reading] { readings.sorted { $0.tightness < $1.tightness } }
    /// The lead, then the others tightest first.
    var byLead: [Meter.Reading] { [lead] + byTightness.filter { $0.meter.id != lead.meter.id } }
    /// In the order set, with a chosen lead first.
    var ordered: [Meter.Reading] { chosen ? [lead] + readings.filter { $0.meter.id != lead.meter.id } : readings }

    /// The header: "CLAUDE ULTRA", "CHATGPT · CODEX PROLITE".
    var title: String { name.uppercased() + (plan.map { " " + $0.uppercased() } ?? "") }
    /// Where two or more headers share a row: "CLAUDE", "CHATGPT".
    var shortName: String { name.components(separatedBy: " · ").first ?? name }

    /// Every meter shown, in groups: the first group leads (Claude's, when there is one), the others follow, tightest
    /// first; or as the app's Meters tab set them (MeterPrefs: hidden, order, names, the small sizes' meter).
    static func all(_ entry: FeedEntry, prefs: MeterPrefs = MeterPrefs.read()) -> [MeterGroup] {
        prefs.shown(meters(entry), at: entry.date).map { MeterGroup($0, at: entry.date, prefs: prefs) }
    }

    /// The feed's meters; from an older feeder, its `limits` (with Claude's per-model weeks from Claude's file);
    /// without a feed, Claude's file alone.
    static func meters(_ entry: FeedEntry) -> [Meter] {
        if let feed = entry.feed {
            if let meters = feed.meters, !meters.all.isEmpty { return meters.all }
            if !feed.limits.isEmpty {
                let models = LimitsFile.read()?.models ?? []
                return feed.limits.flatMap {
                    Meter.adapt($0, models: $0.kind == "claude" ? models : [], chinese: Words.chinese)
                }
            }
        }
        guard let claude = LimitsFile.read() else { return [] }
        return Meter.adapt(claude.limits, models: claude.models, chinese: Words.chinese)
    }
}

enum LimitsFile {
    static var claude: URL { URL(fileURLWithPath: WidgetFeed.home + "/.local/state/deskdash/limits/claude.json") }

    static func read() -> (limits: WidgetFeed.Limits, models: [Meter.ModelWindow])? {
        (try? Data(contentsOf: claude)).flatMap(Meter.claudeFile)
    }
}

extension Words {
    /// "Resets in 1h 42m" within a day, otherwise the weekday and time: "Runs out Fri 14:00".
    /// `short`: whole hours past the first ("Runs out in 12h"), and the weekday alone past a day, for narrow columns.
    static func note(_ r: Meter.Reading, _ now: Date, short: Bool = false) -> String? {
        switch r.note {
        case nil: return nil
        case .rolled: return t("Reset since; not used since", "已重置，之後還沒用過")
        case .reported(let d): return t("Reported " + ago(now.timeIntervalSince(d)), ago(now.timeIntervalSince(d)) + "回報")
        case .runsOut(let date), .resets(let date):
            let runsOut = r.runsOut != nil
            let wait = date.timeIntervalSince(now)
            let at = short ? date.formatted(.dateTime.weekday(.abbreviated))
                : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            let span = short && wait >= 3600 ? (chinese ? "\(Int(wait / 3600)) 小時" : "\(Int(wait / 3600))h") : duration(wait)
            if chinese {
                if wait < 86400 { return runsOut ? "約 \(span)後用完" : "\(span)後重置" }
                return runsOut ? "約\(at)用完" : "\(at)重置"
            }
            if wait < 86400 { return (runsOut ? "Runs out in " : "Resets in ") + span }
            return (runsOut ? "Runs out " : "Resets ") + at
        }
    }
}

// MARK: views

enum MeterColor {
    /// Green with room to spare, amber when it runs out before the reset or is low, red when nearly gone.
    static func color(_ r: Meter.Reading) -> Color {
        switch r.level {
        case .critical: Palette.down
        case .low, .runningOut: Palette.waiting
        case .ok: Palette.up
        }
    }

    /// The figure: white while all is well, else the alert color.
    static func figure(_ r: Meter.Reading) -> Color { r.level == .ok ? Palette.text : color(r) }
}

/// What is left, as a bar in the alert colors, with a white tick where an even pace would leave it. Only for a meter
/// with a share (a balance or budget without a limit has none).
struct MeterBar: View {
    let reading: Meter.Reading
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.faint)
                Capsule().fill(MeterColor.color(reading))
                    .frame(width: max(height, width * (reading.left ?? 0)))
                    .widgetAccentable()
                if let pace = reading.pace {
                    Rectangle().fill(.white)
                        .frame(width: 2, height: height + 4)
                        .offset(x: min(width - 2, max(0, width * pace - 1)))
                }
            }
        }
        .frame(height: height)
    }
}

/// One meter: the figure, large, its name beside it, the bar, and when it resets or runs out. A window's figure is
/// the percent left; a balance's, the amount left; a budget's, the amount spent, with "/ the budget" after it.
struct MeterBlock: View {
    let reading: Meter.Reading
    let now: Date
    let size: CGFloat
    /// The title above the figure rather than beside it, where the width is short.
    var stacked = false
    /// A narrow column (three across a medium widget): no "/ budget" after the figure, a shorter note.
    var narrow = false

    var body: some View {
        let meter = reading.meter
        let title = meter.label ?? meter.name
        VStack(alignment: .leading, spacing: 6) {
            if stacked {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.secondary)
                    .minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(meter.figure(reading))
                    .font(.system(size: size, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(MeterColor.figure(reading))
                    .minimumScaleFactor(0.5)
                if !narrow, let of = meter.ofLimit {
                    Text("/ " + of)
                        .font(.system(size: max(11, size * 0.3), weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
                }
                if !stacked {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
                }
            }
            if reading.left != nil { MeterBar(reading: reading) }
            if let note = Words.note(reading, now, short: narrow) {
                Text(note)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(reading.runsOut != nil ? Palette.waiting : Palette.secondary)
                    .minimumScaleFactor(narrow ? 0.7 : 0.8)
            }
        }
        .lineLimit(1)
    }
}

struct Header: View {
    let group: MeterGroup
    let now: Date
    /// Only the short name, where two headers share a row.
    var compact = false
    /// How old the report is, when it is old; left out where three headers share a row.
    var age = true

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(compact ? group.shortName.uppercased() : group.title)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .kerning(1)
                .foregroundStyle(Palette.secondary)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if age, let updated = group.updated {
                let age = now.timeIntervalSince(updated)
                if age > 1800 {  // an old report: nothing has refreshed it since
                    Text(Words.ago(age))
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(age > 6 * 3600 ? Palette.waiting : Palette.secondary)
                        .fixedSize()
                }
            }
        }
        .lineLimit(1)
    }
}

/// The limits page for one size. Groups: the first leads (Claude's), the others follow, tightest first.
/// A group's lead is its tightest meter, or the one chosen in the app's Meters tab.
///  - Small: the first group's lead, large; under it its next, and the next group's lead.
///  - Medium: one group, two meters side by side (one across the width); two or three groups side by side, each
///    with its lead.
///  - Large: one group of up to three meters, the first large and the others beside each other under it, and how
///    the pace compares; two groups of up to two, one above the other; three or four groups, two by two; more, a list.
///  - Extra large: as large, with up to four meters a group; three to eight groups in a row or two of four.
struct LimitsPage: View {
    let entry: FeedEntry
    let family: WidgetFamily

    var body: some View {
        let groups = MeterGroup.all(entry)
        if let first = groups.first {
            let wide = family == .systemExtraLarge
            switch family {
            case .systemSmall: small(groups)
            case .systemMedium:
                if groups.count == 1 { medium(first) } else { cards(Array(groups.prefix(3)), columns: 3, rows: 1) }
            default:
                let most = groups.map(\.readings.count).max() ?? 0
                if groups.count == 1, most <= (wide ? 4 : 3) {
                    large(first)
                } else if groups.count == 2, most <= (wide ? 4 : 2) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { i, group in
                            if i > 0 { Rectangle().fill(Palette.faint).frame(height: 1) }
                            medium(group, uniform: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if wide {
                    cards(Array(groups.prefix(8)), columns: 4, rows: groups.count > 4 ? 2 : 1)
                } else if groups.count <= 4, groups.count > 2 {
                    cards(groups, columns: 2, rows: 2)
                } else {
                    GroupList(groups: groups, now: entry.date, height: 312)
                }
            }
        } else if entry.feed == nil {
            NoFeed(title: Words.t("LIMITS", "額度"))
        } else {
            // Every meter there is, hidden in the app's Meters tab: say so, rather than that there are none.
            let allHidden = !MeterGroup.meters(entry).isEmpty
            VStack(alignment: .leading, spacing: 6) {
                Caption(Words.t("LIMITS", "額度"))
                Spacer()
                Text(allHidden ? Words.t("All meters hidden", "額度項目都已隱藏") : Words.t("No limits yet", "還沒有額度資料"))
                    .font(.dash(15))
                    .foregroundStyle(Palette.text)
                EmptyHint(allHidden ? Words.t("Click to show them in deskdash Widgets → Meters.", "點一下，到 deskdash Widgets →「額度項目」打開。")
                          : Words.t("Click to see how your tools report them.", "點一下，看各工具怎麼回報額度。"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(allHidden ? AppRoute.settings(tab: "meters").url : AppRoute.welcome(step: "limits").url)
        }
    }

    private func small(_ groups: [MeterGroup]) -> some View {
        let first = groups[0]
        let rows = first.byLead
        // Under the first group's lead (its tightest, or the one chosen): its next, then the other groups' leads, by
        // their short names.
        let others = groups.dropFirst().map { (title: $0.shortName, reading: $0.lead) }
        let minis = rows.dropFirst().prefix(others.isEmpty ? 2 : 1).map { (title: $0.meter.label ?? $0.meter.name, reading: $0) }
            + others.prefix(1)
        return VStack(alignment: .leading, spacing: 0) {
            Header(group: first, now: entry.date, compact: true)
            Spacer(minLength: 4)
            MeterBlock(reading: rows[0], now: entry.date, size: 40, stacked: true)
            ForEach(Array(minis.enumerated()), id: \.offset) { _, row in
                MiniRow(title: row.title, reading: row.reading)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// `uniform`: one figure size whether the group has one meter or more, as when two groups are stacked.
    private func medium(_ group: MeterGroup, uniform: Bool = false) -> some View {
        // The medium size is a small one: the chosen meter first. Larger ones keep the order set.
        let rows = family == .systemMedium ? group.ordered : group.readings
        let across = family == .systemExtraLarge ? 4 : 2
        return VStack(alignment: .leading, spacing: 0) {
            Header(group: group, now: entry.date)
            Spacer(minLength: 6)
            if rows.count == 1 {
                MeterBlock(reading: rows[0], now: entry.date, size: uniform ? 40 : 48, stacked: uniform)
                Spacer(minLength: 0)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(rows.prefix(across).enumerated()), id: \.offset) { _, row in
                        // Titles above the figures: beside them, a longer one ("Fable 本週剩餘") shrank its figure.
                        MeterBlock(reading: row, now: entry.date, size: 40, stacked: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Groups side by side, `columns` to a row: each its short name, its tightest meter, and its next ones in a line
    /// each where there is room.
    private func cards(_ groups: [MeterGroup], columns: Int, rows: Int) -> some View {
        let perRow = max(1, min(columns, Int((Double(groups.count) / Double(rows)).rounded(.up))))
        let lines = stride(from: 0, to: groups.count, by: perRow).map { Array(groups[$0..<min(groups.count, $0 + perRow)]) }
        let size: CGFloat = perRow >= 3 || rows > 1 ? 32 : 40
        // Lines under the figure: none in a short row or a full medium, else as many as fit the height.
        let minis = family == .systemMedium ? 0 : rows > 1 ? (family == .systemExtraLarge ? 0 : 1) : 4
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                if i > 0 { Rectangle().fill(Palette.faint).frame(height: 1) }
                HStack(alignment: .top, spacing: perRow >= 4 ? 14 : 18) {
                    ForEach(Array(line.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 0) {
                            Header(group: group, now: entry.date, compact: true, age: perRow <= 2)
                            // A fixed gap, not a spacer: blocks with and without a bar or note start level.
                            Color.clear.frame(height: 8)
                            MeterBlock(reading: group.lead, now: entry.date, size: size, stacked: true,
                                       narrow: perRow >= 3 && family != .systemExtraLarge)
                            ForEach(Array(group.byLead.dropFirst().prefix(minis).enumerated()), id: \.offset) { _, r in
                                MiniRow(title: r.meter.label ?? r.meter.name, reading: r).padding(.top, 7)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    // Keep the columns' width when the last row is short.
                    ForEach(0..<(perRow - line.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func large(_ group: MeterGroup) -> some View {
        let rows = group.readings
        let wide = family == .systemExtraLarge
        return VStack(alignment: .leading, spacing: 0) {
            Header(group: group, now: entry.date)
            Spacer(minLength: 8)
            MeterBlock(reading: rows[0], now: entry.date, size: wide ? 84 : 72)
            if rows.count > 1 {
                Rectangle().fill(Palette.faint).frame(height: 1).padding(.vertical, 14)
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(rows.dropFirst().prefix(wide ? 3 : 2).enumerated()), id: \.offset) { _, row in
                        // An amount ("1,250 credits") leaves no room for its title beside it.
                        MeterBlock(reading: row, now: entry.date, size: 34, stacked: row.meter.kind != .window)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Spacer(minLength: 8)
            PaceNote(reading: rows[0])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Many groups as a list: each its header and a line per meter, as many as fit `height`; a group that does not fit
/// whole shows its tightest meters first, and the groups that do not fit at all are left out.
struct GroupList: View {
    let groups: [MeterGroup]
    let now: Date
    let height: CGFloat

    static let header: CGFloat = 15, row: CGFloat = 16, gap: CGFloat = 10, spacing: CGFloat = 5

    static func fit(_ groups: [MeterGroup], height: CGFloat) -> [(group: MeterGroup, rows: [Meter.Reading])] {
        var room = height
        var out: [(MeterGroup, [Meter.Reading])] = []
        for group in groups {
            let cost = (out.isEmpty ? 0 : gap) + header
            let fits = Int((room - cost) / (row + spacing))
            guard fits >= 1 else { break }
            let rows = fits >= group.readings.count ? group.readings : Array(group.byTightness.prefix(fits))
            out.append((group, rows))
            room -= cost + CGFloat(rows.count) * (row + spacing)
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(Array(Self.fit(groups, height: height).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: Self.spacing) {
                    Header(group: item.group, now: now).frame(height: Self.header)
                    ForEach(Array(item.rows.enumerated()), id: \.offset) { _, r in
                        MiniRow(title: r.meter.label ?? r.meter.name, reading: r, big: true).frame(height: Self.row)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One meter in a line: its name, a thin bar (where it has a share), the figure.
struct MiniRow: View {
    let title: String
    let reading: Meter.Reading
    var big = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.dash(big ? 11 : 10, .semibold)).foregroundStyle(Palette.secondary)
                .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
            if reading.left != nil {
                MeterBar(reading: reading, height: 5).frame(minWidth: 16)
            } else {
                Spacer(minLength: 4)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(reading.meter.figure(reading)).font(.dash(big ? 13 : 11)).monospacedDigit()
                    .foregroundStyle(MeterColor.figure(reading))
                if big, let of = reading.meter.ofLimit {
                    Text("/ " + of).font(.dash(10, .semibold)).foregroundStyle(Palette.secondary)
                }
            }
            .fixedSize()
        }
    }
}

/// How what is left compares with an even pace (the bar's white tick), in words.
struct PaceNote: View {
    let reading: Meter.Reading

    var body: some View {
        if let pace = reading.pace, let left = reading.left {
            let even = 100 * pace
            let ahead = Int((100 * left - even).rounded())
            let text = ahead >= 0
                ? Words.t("At an even pace \(Int(even.rounded()))% would be left: \(ahead)% to spare.",
                          "照平均速度，現在應剩 \(Int(even.rounded()))%，你多留了 \(ahead)%。")
                : Words.t("At an even pace \(Int(even.rounded()))% would be left: \(-ahead)% over.",
                          "照平均速度，現在應剩 \(Int(even.rounded()))%，你多用了 \(-ahead)%。")
            Text(text)
                .font(.dash(13, .medium))
                .foregroundStyle(ahead >= 0 ? Palette.secondary : Palette.waiting)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
