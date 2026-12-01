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

    var left: Double { max(0, min(100, 100 - used)) }

    /// Past its reset time the window has started over. Until the agent reports again, nothing of it is used.
    func at(_ now: Date) -> UsageWindow {
        guard let resetsAt, now >= resetsAt, length > 0 else { return self }
        let periods = (now.timeIntervalSince(resetsAt) / length).rounded(.down) + 1
        return UsageWindow(used: 0, resetsAt: resetsAt + periods * length, length: length)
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
    let plan: String?
    let session: UsageWindow?
    let week: UsageWindow?
    let updated: Date

    func at(_ now: Date) -> PlanLimits {
        PlanLimits(plan: plan, session: session?.at(now), week: week?.at(now), updated: updated)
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
        return PlanLimits(plan: root["plan"] as? String, session: session, week: week, updated: updated)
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

// MARK: timeline

struct LimitsEntry: TimelineEntry {
    let date: Date
    let limits: PlanLimits?
}

struct LimitsProvider: TimelineProvider {
    func placeholder(in context: Context) -> LimitsEntry {
        LimitsEntry(date: Date(), limits: .demo(Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (LimitsEntry) -> Void) {
        let now = Date()
        // The gallery shows sample numbers until there are real ones.
        completion(LimitsEntry(date: now, limits: LimitsFile.read() ?? (context.isPreview ? .demo(now) : nil)))
    }

    /// One read, then an entry every 5 minutes so "resets in" and the pace tick move; the file is read again after
    /// 15 minutes, or at once when `deskdash-widgets reload` (hooks/claude-usage.sh calls it) asks.
    func getTimeline(in context: Context, completion: @escaping (Timeline<LimitsEntry>) -> Void) {
        let now = Date()
        let limits = LimitsFile.read()
        let entries = (0..<12).map { LimitsEntry(date: now + Double($0) * 300, limits: limits) }
        completion(Timeline(entries: entries, policy: .after(now + 15 * 60)))
    }
}

// MARK: words

enum Words {
    static let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

    static func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let (h, m) = (s / 3600, s % 3600 / 60)
        if chinese { return h == 0 ? "\(max(m, 1)) 分" : m == 0 ? "\(h) 小時" : "\(h) 小時 \(m) 分" }
        return h == 0 ? "\(max(m, 1))m" : m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// "Resets in 1h 42m" within a day, otherwise the weekday and time: "Runs out Fri 14:00".
    static func note(_ w: UsageWindow, _ now: Date) -> String? {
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

    static func ago(_ seconds: TimeInterval) -> String {
        chinese ? "\(duration(seconds))前" : "\(duration(seconds)) ago"
    }
}

// MARK: views

enum Palette {
    static let text = Color(white: 0.96)
    static let secondary = Color(white: 0.62)
    static let track = Color(white: 0.22)
    static let up = Color(red: 0.19, green: 0.84, blue: 0.35)
    static let waiting = Color(red: 1.0, green: 0.7, blue: 0.0)
    static let down = Color(red: 1.0, green: 0.3, blue: 0.26)

    /// Green with room to spare, amber when it runs out before the reset or is under 20% left, red under 10%.
    static func color(_ w: UsageWindow, _ now: Date) -> Color {
        if w.left < 10 { return down }
        if w.left < 20 || w.runsOut(now) != nil { return waiting }
        return up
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
                Capsule().fill(Palette.track)
                Capsule().fill(Palette.color(window, now))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let window {
                let color = Palette.color(window, now)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(Int(window.left.rounded()))%")
                        .font(.system(size: size, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color == Palette.up ? Palette.text : color)
                        .minimumScaleFactor(0.6)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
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
                    .foregroundStyle(Palette.track)
            }
        }
        .lineLimit(1)
    }
}

struct Header: View {
    let limits: PlanLimits
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("CLAUDE" + (limits.plan.map { " " + $0.uppercased() } ?? ""))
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

struct LimitsWidgetView: View {
    let entry: LimitsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View { LimitsContent(entry: entry, family: family) }
}

/// The widget's face for one size; apart from LimitsWidgetView so `snapshot` can draw each size.
struct LimitsContent: View {
    let entry: LimitsEntry
    let family: WidgetFamily

    private var sessionTitle: String { Words.t("LEFT 5H", "5 小時剩餘") }
    private var weekTitle: String { Words.t("LEFT WEEK", "本週剩餘") }

    var body: some View {
        if let limits = entry.limits?.at(entry.date) {
            switch family {
            case .systemSmall: small(limits)
            default: medium(limits)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("CLAUDE")
                    .font(.system(size: 11, weight: .heavy, design: .rounded)).kerning(1)
                    .foregroundStyle(Palette.secondary)
                Spacer()
                Text(Words.t("No limits yet", "還沒有額度資料"))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.text)
                Text(Words.t("A Claude session in the desktop app writes them.", "在 Claude 桌面版用一次，就會更新。"))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The window closest to running out large; the other, if reported, as a line under it.
    private func small(_ limits: PlanLimits) -> some View {
        let windows = [(sessionTitle, limits.session), (weekTitle, limits.week)].compactMap { t, w in w.map { (t, $0) } }
        let main = windows.min { $0.1.left < $1.1.left } ?? windows[0]
        let other = windows.first { $0.0 != main.0 }
        return VStack(alignment: .leading, spacing: 0) {
            Header(limits: limits, now: entry.date)
            Spacer(minLength: 4)
            WindowBlock(title: main.0, window: main.1, now: entry.date, size: 40)
            if let other {
                Spacer(minLength: 6)
                HStack(spacing: 6) {
                    Text(other.0)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize()
                    LimitBar(window: other.1, now: entry.date, height: 5)
                    Text("\(Int(other.1.left.rounded()))%")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Palette.text)
                        .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Both windows side by side, as on the dock screen's limits page.
    /// With only one window reported (the desktop app sometimes leaves out the 5-hour one), that one across the width.
    private func medium(_ limits: PlanLimits) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(limits: limits, now: entry.date)
            Spacer(minLength: 6)
            if limits.session == nil || limits.week == nil {
                WindowBlock(title: limits.session == nil ? weekTitle : sessionTitle,
                            window: limits.session ?? limits.week, now: entry.date, size: 48)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    WindowBlock(title: sessionTitle, window: limits.session, now: entry.date, size: 40)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    WindowBlock(title: weekTitle, window: limits.week, now: entry.date, size: 40)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: widget

struct LimitsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "deskdash.limits", provider: LimitsProvider()) { entry in
            LimitsWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName(Words.t("Claude limits", "Claude 額度"))
        .description(Words.t("What is left of Claude's plan limits, as on deskdash's limits page.",
                             "Claude 方案還剩多少額度，和 deskdash 的額度頁一樣。"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#if !SNAPSHOT
@main
#endif
struct DeskDashWidgets: WidgetBundle {
    var body: some Widget {
        LimitsWidget()
    }
}
