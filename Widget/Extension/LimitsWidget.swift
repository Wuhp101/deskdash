import Foundation
import SwiftUI
import WidgetKit

// deskdash's limits page as a macOS desktop widget: what is left of Claude's plan limits, from the same file the
// limits page reads (~/.local/state/deskdash/limits/claude.json, written by hooks/claude-statusline.sh or
// hooks/claude-usage.sh). The widget is sandboxed; its entitlements allow reading that one folder and nothing else.

// MARK: model

/// One usage window (the 5-hour session, or the week), as in Sources/deskdash/Limits.swift.
struct UsageWindow: Equatable {
    let used: Double  // percent, 0 to 100
    let resetsAt: Date?
    let length: TimeInterval
    /// It has reset since the agent last reported: "nothing used" is assumed, not reported.
    var rolled = false

    var left: Double { max(0, min(100, 100 - used)) }

    /// Past its reset time the window has started over. Until the agent reports again, nothing of it is used.
    func at(_ now: Date) -> UsageWindow {
        guard let resetsAt, now >= resetsAt, length > 0 else { return self }
        let periods = (now.timeIntervalSince(resetsAt) / length).rounded(.down) + 1
        return UsageWindow(used: 0, resetsAt: resetsAt + periods * length, length: length, rolled: true)
    }

    /// The share of the window gone by, 0 to 1: what an even pace would have used by now.
    func elapsed(_ now: Date) -> Double? {
        guard let resetsAt, length > 0 else { return nil }
        return min(1, max(0, 1 - resetsAt.timeIntervalSince(now) / length))
    }

    /// When it runs out at the pace so far, if that comes before the reset.
    func runsOut(_ now: Date) -> Date? {
        guard let resetsAt, let elapsed = elapsed(now), elapsed > 0.02, used > 0 else { return nil }
        let out = now + (100 - used) / (used / (elapsed * length))
        return out < resetsAt ? out : nil
    }
}

struct PlanLimits: Equatable {
    var kind = "claude"
    let plan: String?
    let session: UsageWindow?
    let week: UsageWindow?
    let updated: Date
    /// A plan's weekly limits for one model (Claude's Fable or Opus), beside the one for all models.
    var models: [ModelWindow] = []

    struct ModelWindow: Equatable {
        let name: String
        let window: UsageWindow
    }

    func at(_ now: Date) -> PlanLimits {
        PlanLimits(kind: kind, plan: plan, session: session?.at(now), week: week?.at(now), updated: updated,
                   models: models.map { ModelWindow(name: $0.name, window: $0.window.at(now)) })
    }

    /// The agent as the header names it: Codex runs on the owner's ChatGPT plan.
    var title: String { kind == "codex" ? "CHATGPT · CODEX" : kind.uppercased() }

    /// The window closest to running out, titled.
    var tightest: (title: String, window: UsageWindow)? { rows.min { $0.window.left < $1.window.left } }

    /// Every window, titled: the 5 hours, the week, then each model's week.
    var rows: [(title: String, window: UsageWindow)] {
        var out: [(String, UsageWindow)] = []
        if let session { out.append((Words.t("LEFT 5H", "5 小時剩餘"), session)) }
        if let week { out.append((Words.t("LEFT WEEK", "本週剩餘"), week)) }
        for m in models { out.append((Words.t("\(m.name.uppercased()) WEEK", "\(m.name) 本週剩餘"), m.window)) }
        return out
    }

    static func demo(_ now: Date) -> PlanLimits {
        PlanLimits(plan: "max", session: UsageWindow(used: 38, resetsAt: now + 6120, length: 5 * 3600),
                   week: UsageWindow(used: 69, resetsAt: now + 3.3 * 86400, length: 7 * 86400), updated: now - 40)
    }
}

enum LimitsFile {
    /// The real home folder: in the sandbox, NSHomeDirectory() is the widget's container.
    static var home: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    static var claude: URL { URL(fileURLWithPath: home + "/.local/state/deskdash/limits/claude.json") }

    static func read() -> PlanLimits? {
        guard let data = try? Data(contentsOf: claude),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limits"] as? [String: Any]
        else { return nil }
        func window(_ key: String, _ length: TimeInterval) -> UsageWindow? {
            guard let w = limits[key] as? [String: Any], let used = number(w["used_percentage"]) else { return nil }
            return UsageWindow(used: used, resetsAt: date(w["resets_at"]), length: length)
        }
        let session = window("five_hour", 5 * 3600)
        let week = window("seven_day", 7 * 86400)
        guard session != nil || week != nil else { return nil }
        let updated = number(root["updatedAt"]).map { Date(timeIntervalSince1970: $0 > 1e12 ? $0 / 1000 : $0) } ?? Date()
        return PlanLimits(plan: root["plan"] as? String, session: session, week: week, updated: updated,
                          models: models(root))
    }

    /// weekly_models, which hooks/claude-usage.sh writes from the desktop app's usage card.
    static func models(_ root: [String: Any]? = nil) -> [PlanLimits.ModelWindow] {
        let root = root ?? (try? Data(contentsOf: claude)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard let list = root?["weekly_models"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard let name = m["name"] as? String, !name.isEmpty, let used = number(m["used_percentage"]) else { return nil }
            return .init(name: name, window: UsageWindow(used: used, resetsAt: date(m["resets_at"]), length: 7 * 86400))
        }
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
    }

    /// Epoch seconds or milliseconds, or an ISO 8601 string with or without fractional seconds.
    private static func date(_ value: Any?) -> Date? {
        if let n = number(value) { return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
        guard let s = value as? String else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: s)
    }
}

// MARK: from the feed

extension PlanLimits {
    init(_ l: WidgetFeed.Limits) {
        func window(_ w: WidgetFeed.Limits.Window?) -> UsageWindow? {
            w.map { UsageWindow(used: $0.used, resetsAt: $0.resetsAt, length: $0.length) }
        }
        self.init(kind: l.kind, plan: l.plan, session: window(l.session), week: window(l.week), updated: l.updated)
    }

    /// deskdash's feed has every agent's limits; without deskdash running, Claude's file alone still does.
    static func all(_ entry: FeedEntry) -> [PlanLimits] {
        if let feed = entry.feed, !feed.limits.isEmpty {
            // deskdash's feed leaves out the per-model weeks; they come from Claude's file itself.
            return feed.limits.map { l in
                var p = PlanLimits(l)
                if p.kind == "claude" { p.models = LimitsFile.models() }
                return p
            }
        }
        return LimitsFile.read().map { [$0] } ?? []
    }
}

extension Words {
    /// "Resets in 1h 42m" within a day, otherwise the weekday and time: "Runs out Fri 14:00".
    static func note(_ w: UsageWindow, _ now: Date) -> String? {
        if w.rolled { return t("Reset since; not used since", "已重置，之後還沒用過") }
        let runsOut = w.runsOut(now)
        guard let date = runsOut ?? w.resetsAt else { return nil }
        let wait = date.timeIntervalSince(now)
        let at = date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        if chinese {
            if wait < 86400 { return runsOut != nil ? "約 \(duration(wait))後用完" : "\(duration(wait))後重置" }
            return runsOut != nil ? "約\(at)用完" : "\(at)重置"
        }
        if wait < 86400 { return (runsOut != nil ? "Runs out in " : "Resets in ") + duration(wait) }
        return (runsOut != nil ? "Runs out " : "Resets ") + at
    }
}

// MARK: views

enum LimitColor {
    /// Green with room to spare, amber when it runs out before the reset or is under 20% left, red under 10%.
    static func color(_ w: UsageWindow, _ now: Date) -> Color {
        if w.left < 10 { return Palette.down }
        if w.left < 20 || w.runsOut(now) != nil { return Palette.waiting }
        return Palette.up
    }
}

/// What is left, as a bar in the alert colors, with a white tick where an even pace would leave it.
struct LimitBar: View {
    let window: UsageWindow
    let now: Date
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.faint)
                Capsule().fill(LimitColor.color(window, now))
                    .frame(width: max(height, width * window.left / 100))
                    .widgetAccentable()
                if let elapsed = window.elapsed(now) {
                    Rectangle().fill(.white)
                        .frame(width: 2, height: height + 4)
                        .offset(x: min(width - 2, max(0, width * (1 - elapsed) - 1)))
                }
            }
        }
        .frame(height: height)
    }
}

/// One window: the percentage left, large, its name beside it, the bar, and when it resets or runs out.
struct WindowBlock: View {
    let title: String
    let window: UsageWindow?
    let now: Date
    let size: CGFloat
    /// The title above the figure rather than beside it, where the width is short (the small size).
    var stacked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let window {
                let color = LimitColor.color(window, now)
                if stacked {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(Int(window.left.rounded()))%")
                        .font(.system(size: size, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color == Palette.up ? Palette.text : color)
                        .minimumScaleFactor(0.6)
                    if !stacked {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Palette.secondary)
                            .fixedSize()
                    }
                }
                LimitBar(window: window, now: now)
                if let note = Words.note(window, now) {
                    Text(note)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(window.runsOut(now) != nil ? Palette.waiting : Palette.secondary)
                        .minimumScaleFactor(0.8)
                }
            } else {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.secondary)
                Text(Words.t("Not reported", "沒有回報"))
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.faint)
            }
        }
        .lineLimit(1)
    }
}

struct Header: View {
    let limits: PlanLimits
    let now: Date
    /// Only the agent's short name, where two headers share a row.
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(compact ? (limits.kind == "codex" ? "CHATGPT" : limits.kind.uppercased()) : limits.title + (limits.plan.map { " " + $0.uppercased() } ?? ""))
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .kerning(1)
                .foregroundStyle(Palette.secondary)
            Spacer(minLength: 4)
            let age = now.timeIntervalSince(limits.updated)
            if age > 1800 {  // an old report: no Claude session has refreshed it since
                Text(Words.ago(age))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(age > 6 * 3600 ? Palette.waiting : Palette.secondary)
            }
        }
        .lineLimit(1)
    }
}

/// The limits page for one size. Small: the window closest to running out, the next under it. Medium: two windows
/// side by side (one across the width when there is only one). Large and extra large, one agent: its first window
/// large, the others beside each other under it, and how the pace compares; two agents, one above the other.
struct LimitsPage: View {
    let entry: FeedEntry
    let family: WidgetFamily

    var body: some View {
        let all = PlanLimits.all(entry).map { $0.at(entry.date) }
        if let first = all.first {
            switch family {
            case .systemSmall: small(first)
            case .systemMedium:
                if all.count > 1 { mediumAgents(Array(all.prefix(2))) } else { medium(first) }
            default:
                if all.count == 1 {
                    large(first)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(all.prefix(2).enumerated()), id: \.offset) { i, limits in
                            if i > 0 { Rectangle().fill(Palette.faint).frame(height: 1) }
                            medium(limits, uniform: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Caption("CLAUDE")
                Spacer()
                Text(Words.t("No limits yet", "還沒有額度資料"))
                    .font(.dash(15))
                    .foregroundStyle(Palette.text)
                Text(Words.t("A Claude session in the desktop app writes them.", "在 Claude 桌面版用一次，就會更新。"))
                    .font(.dash(11, .medium))
                    .foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func small(_ limits: PlanLimits) -> some View {
        let rows = limits.rows.sorted { $0.window.left < $1.window.left }
        // Under the first agent's tightest window: its next, then the other agents' tightest (Codex's, as "ChatGPT").
        let others = PlanLimits.all(entry).dropFirst().compactMap { other -> (title: String, window: UsageWindow)? in
            other.at(entry.date).tightest.map { (other.kind == "codex" ? "ChatGPT" : other.kind.capitalized, $0.window) }
        }
        let minis = Array(rows.dropFirst().prefix(others.isEmpty ? 2 : 1)) + others.prefix(1)
        return VStack(alignment: .leading, spacing: 0) {
            Header(limits: limits, now: entry.date, compact: true)
            Spacer(minLength: 4)
            WindowBlock(title: rows[0].title, window: rows[0].window, now: entry.date, size: 40, stacked: true)
            ForEach(Array(minis.enumerated()), id: \.offset) { _, row in
                MiniRow(title: row.title, window: row.window, now: entry.date)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// `uniform`: one figure size whether the agent has one window or two, as when two agents are stacked.
    private func medium(_ limits: PlanLimits, uniform: Bool = false) -> some View {
        let rows = limits.rows
        return VStack(alignment: .leading, spacing: 0) {
            Header(limits: limits, now: entry.date)
            Spacer(minLength: 6)
            if rows.count == 1 {
                WindowBlock(title: rows[0].title, window: rows[0].window, now: entry.date, size: uniform ? 40 : 48,
                            stacked: uniform)
                Spacer(minLength: 0)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(rows.prefix(2).enumerated()), id: \.offset) { _, row in
                        // Titles above the figures: beside them, a longer one ("Fable 本週剩餘") shrank its figure.
                        WindowBlock(title: row.title, window: row.window, now: entry.date, size: 40, stacked: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Two agents side by side, each with its tightest window.
    private func mediumAgents(_ agents: [PlanLimits]) -> some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(Array(agents.enumerated()), id: \.offset) { _, limits in
                VStack(alignment: .leading, spacing: 0) {
                    Header(limits: limits, now: entry.date, compact: true)
                    Spacer(minLength: 6)
                    if let row = limits.tightest {
                        WindowBlock(title: row.title, window: row.window, now: entry.date, size: 40, stacked: true)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func large(_ limits: PlanLimits) -> some View {
        let rows = limits.rows
        let wide = family == .systemExtraLarge
        return VStack(alignment: .leading, spacing: 0) {
            Header(limits: limits, now: entry.date)
            Spacer(minLength: 8)
            WindowBlock(title: rows[0].title, window: rows[0].window, now: entry.date, size: wide ? 84 : 72)
            if rows.count > 1 {
                Rectangle().fill(Palette.faint).frame(height: 1).padding(.vertical, 14)
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(rows.dropFirst().prefix(wide ? 3 : 2).enumerated()), id: \.offset) { _, row in
                        WindowBlock(title: row.title, window: row.window, now: entry.date, size: 34)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Spacer(minLength: 8)
            PaceNote(window: rows[0].window, now: entry.date)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One window in a line: its name, a thin bar, what is left.
struct MiniRow: View {
    let title: String
    let window: UsageWindow
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.dash(10, .semibold)).foregroundStyle(Palette.secondary).fixedSize()
            LimitBar(window: window, now: now, height: 5)
            Text("\(Int(window.left.rounded()))%").font(.dash(11)).monospacedDigit()
                .foregroundStyle(LimitColor.color(window, now) == Palette.up ? Palette.text : LimitColor.color(window, now))
                .fixedSize()
        }
    }
}

/// How what is left compares with an even pace (the bar's white tick), in words.
struct PaceNote: View {
    let window: UsageWindow
    let now: Date

    var body: some View {
        if let elapsed = window.elapsed(now) {
            let even = 100 * (1 - elapsed)
            let ahead = Int((window.left - even).rounded())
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
