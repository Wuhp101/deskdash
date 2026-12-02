import AppKit
import SwiftUI
import WidgetKit

// What every deskdash widget shares: the feed as a timeline, the dashboard's colors and words, and small views.

// MARK: timeline

/// The feed as one widget's timeline entry, with its pictures decoded.
struct FeedEntry: TimelineEntry {
    let date: Date
    let feed: WidgetFeed?
    var cover: NSImage?
    var photo: NSImage?
    /// The rotating widget's page for this entry, and the pages it turns through.
    var page: String?
    var pages: [String]?
    /// Prices for the symbols in the widget's own settings, in place of deskdash's.
    var markets: [WidgetFeed.Market]?

    /// The feed is old: deskdash has stopped writing it (quit, or the Mac was asleep).
    var stale: Bool { feed.map { date.timeIntervalSince($0.written) > 15 * 60 } ?? true }
}

enum FeedSource {
    /// The newest feed with its pictures; the sample one for the gallery when there is none.
    static func entry(at date: Date = Date(), preview: Bool = false) -> FeedEntry {
        guard let feed = WidgetFeed.read() else {
            return preview ? FeedEntry(date: date, feed: .demo(date), cover: nil, photo: nil) : FeedEntry(date: date, feed: nil)
        }
        Words.chinese = feed.chinese
        let dir = WidgetFeed.directory
        func image(_ file: String?) -> NSImage? { file.flatMap { NSImage(contentsOf: dir.appendingPathComponent($0)) } }
        return FeedEntry(date: date, feed: feed, cover: image(feed.track?.cover), photo: image(feed.photo?.file))
    }
}

/// One entry now; deskdash asks for a new timeline whenever the feed changes (at most once a minute), and after
/// 5 minutes the widget reads it again regardless. Live parts (the clock, a track's progress, "resets in") are drawn
/// with styles macOS keeps current between entries.
struct FeedProvider: TimelineProvider {
    func placeholder(in context: Context) -> FeedEntry {
        FeedEntry(date: Date(), feed: .demo(Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (FeedEntry) -> Void) {
        completion(FeedSource.entry(preview: context.isPreview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FeedEntry>) -> Void) {
        let now = Date()
        let first = FeedSource.entry(at: now)
        // An entry a minute keeps minute-level numbers ("resets in 1h 42m", "3 min ago") moving between reloads.
        let entries = (0..<5).map { i in
            var e = first
            e = FeedEntry(date: now + Double(i) * 60, feed: e.feed, cover: e.cover, photo: e.photo)
            return e
        }
        completion(Timeline(entries: entries, policy: .after(now + 5 * 60)))
    }
}

// MARK: words

enum Words {
    nonisolated(unsafe) static var chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

    static func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let (d, h, m) = (s / 86400, s % 86400 / 3600, s % 3600 / 60)
        if chinese {
            if d > 0 { return h == 0 ? "\(d) 天" : "\(d) 天 \(h) 小時" }
            return h == 0 ? "\(max(m, 1)) 分" : m == 0 ? "\(h) 小時" : "\(h) 小時 \(m) 分"
        }
        if d > 0 { return h == 0 ? "\(d)d" : "\(d)d \(h)h" }
        return h == 0 ? "\(max(m, 1))m" : m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// "3 小時 20 分前" within a day; whole days after that ("12 天前"), where hours no longer matter.
    static func ago(_ seconds: TimeInterval) -> String {
        let span = seconds >= 86400 ? (chinese ? "\(Int(seconds / 86400)) 天" : "\(Int(seconds / 86400))d") : duration(seconds)
        return chinese ? "\(span)前" : "\(span) ago"
    }

    /// 208M, 2.76B: three significant digits.
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        func three(_ x: Double, _ unit: String) -> String {
            (x >= 100 ? String(format: "%.0f", x) : x >= 10 ? String(format: "%.1f", x) : String(format: "%.2f", x)) + unit
        }
        if v >= 1e9 { return three(v / 1e9, "B") }
        if v >= 1e6 { return three(v / 1e6, "M") }
        if v >= 1e3 { return three(v / 1e3, "K") }
        return "\(n)"
    }

    static func bytes(_ b: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = b, i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        return (v >= 100 || i == 0 ? String(format: "%.0f", v) : String(format: "%.1f", v)) + " " + units[i]
    }

    static func rate(_ b: Double?) -> String { b.map { bytes($0) + "/s" } ?? "–" }

    static func percent(_ fraction: Double?) -> String { fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }

    static func price(_ p: Double) -> String {
        let digits = p >= 1000 ? 0 : p >= 100 ? 2 : p >= 1 ? 3 : 5
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: p)) ?? "\(p)"
    }

    static func state(_ state: String) -> String {
        switch state {
        case "waiting": t("NEEDS YOU", "等你回覆")
        case "working": t("WORKING", "進行中")
        case "done": t("DONE", "完成")
        default: t("IDLE", "閒置")
        }
    }
}

// MARK: colors and type

enum Palette {
    static let text = Color(white: 0.96)
    static let secondary = Color(white: 0.62)
    static let faint = Color(white: 0.22)
    static let panel = Color(white: 0.09)
    static let up = Color(red: 0.19, green: 0.84, blue: 0.35)
    static let waiting = Color(red: 1.0, green: 0.7, blue: 0.0)
    static let down = Color(red: 1.0, green: 0.3, blue: 0.26)
    static let working = Color(red: 0.26, green: 0.62, blue: 1.0)
    static let idle = Color(white: 0.4)
    static let humidity = Color(red: 0.45, green: 0.76, blue: 1.0)

    /// The drop's color by how the air feels: orange under 30% (dry), light blue to 70% (comfortable), a deep blue
    /// above (humid).
    static func humidity(_ percent: Double) -> Color {
        percent < 30 ? waiting : percent <= 70 ? humidity : Color(red: 0.2, green: 0.42, blue: 0.95)
    }

    static func state(_ state: String) -> Color {
        switch state {
        case "waiting": waiting
        case "working": working
        case "done": up
        default: idle
        }
    }

    /// Green below `fair`, amber below `poor`, red above.
    static func quality(_ value: Double?, fair: Double, poor: Double) -> Color {
        guard let value else { return faint }
        return value < fair ? up : value < poor ? waiting : down
    }
}

extension Font {
    static func dash(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

// MARK: views

/// Small spaced capitals over a figure: "TODAY", "CPU".
struct Caption: View {
    let text: String
    var color = Palette.secondary
    var size: CGFloat = 11

    init(_ text: String, color: Color = Palette.secondary, size: CGFloat = 11) {
        self.text = text
        self.color = color
        self.size = size
    }

    var body: some View {
        Text(text)
            .font(.dash(size, .heavy))
            .kerning(Words.chinese ? 0 : 1)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// A figure with its unit smaller after it: "23%", "51°".
struct Figure: View {
    let value: String
    var unit = ""
    var size: CGFloat
    var color = Palette.text

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(value).font(.dash(size)).monospacedDigit()
            if !unit.isEmpty { Text(unit).font(.dash(size * 0.5)) }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}

/// A rounded bar filled to `value` (0...1).
struct FillBar: View {
    let value: Double
    var color = Palette.up
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.faint)
                Capsule().fill(color)
                    .frame(width: max(value > 0 ? height : 0, geo.size.width * min(1, max(0, value))))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

/// A line over a shaded area, for a series of 0...max values; gaps where a value is missing.
struct AreaChart: View {
    let values: [Double?]
    var maximum: Double? = nil
    var color = Palette.up

    var body: some View {
        GeometryReader { geo in
            let points = values.compactMap { $0 }
            let top = max(maximum ?? (points.max() ?? 1), 1e-9)
            let n = max(values.count - 1, 1)
            let w = geo.size.width, h = geo.size.height
            let coords: [CGPoint?] = values.enumerated().map { i, v in
                v.map { CGPoint(x: w * Double(i) / Double(n), y: h * (1 - min(1, max(0, $0 / top)))) }
            }
            ZStack {
                Path { p in
                    var open = false
                    var startX: CGFloat = 0
                    var lastX: CGFloat = 0
                    for c in coords {
                        guard let c else {
                            if open { p.addLine(to: CGPoint(x: lastX, y: h)); p.addLine(to: CGPoint(x: startX, y: h)); p.closeSubpath() }
                            open = false
                            continue
                        }
                        if open { p.addLine(to: c) } else { p.move(to: c); startX = c.x; open = true }
                        lastX = c.x
                    }
                    if open { p.addLine(to: CGPoint(x: lastX, y: h)); p.addLine(to: CGPoint(x: startX, y: h)); p.closeSubpath() }
                }
                .fill(color.opacity(0.25))
                Path { p in
                    var open = false
                    for c in coords {
                        guard let c else { open = false; continue }
                        if open { p.addLine(to: c) } else { p.move(to: c); open = true }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                .widgetAccentable()
            }
        }
    }
}

/// The last price moves as a thin line, scaled to its own range.
struct Sparkline: View {
    let values: [Double]
    var color: Color

    var body: some View {
        GeometryReader { geo in
            if let lo = values.min(), let hi = values.max(), values.count > 1 {
                let span = max(hi - lo, 1e-12)
                Path { p in
                    for (i, v) in values.enumerated() {
                        let pt = CGPoint(x: geo.size.width * Double(i) / Double(values.count - 1),
                                         y: geo.size.height * (1 - (v - lo) / span))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}

/// What a widget shows without a feed: deskdash is not running on this Mac.
struct NoFeed: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caption(title).minimumScaleFactor(0.6)  // a board's own name can be long
            Spacer(minLength: 0)
            Text(Words.t("deskdash isn't running", "deskdash 沒有在執行"))
                .font(.dash(14))
                .foregroundStyle(Palette.text)
            EmptyHint(Words.t("Click to open deskdash Widgets and start it.", "點一下，打開 deskdash Widgets 啟動它。"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(AppRoute.feeder.url)
    }
}

/// A corner note that the numbers are old.
struct StaleNote: View {
    let entry: FeedEntry

    var body: some View {
        if entry.stale, let feed = entry.feed {
            Text(Words.ago(entry.date.timeIntervalSince(feed.written)))
                .font(.dash(10, .medium))
                .foregroundStyle(Palette.waiting)
                .padding(.horizontal, 4)
                .background(Capsule().fill(Color.black.opacity(0.85)))  // over whatever the page has in that corner
                .widgetURL(AppRoute.feeder.url)  // the feeder has stopped writing: a click shows why
        }
    }
}

extension View {
    /// The dashboard's black, edge to edge.
    func dashBackground() -> some View {
        containerBackground(for: .widget) { Color.black }
    }
}
