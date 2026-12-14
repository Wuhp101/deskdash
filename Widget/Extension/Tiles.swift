import AppKit
import SwiftUI
import WidgetKit

// The Board widget's tiles: each kind in WidgetBoards.swift's catalog (`BoardTileKind.all`), drawn for the span it is
// given. A cell is 70 to 80 points square in every widget size, so a 1x1 tile holds a caption and one figure, a 2x1 adds
// a chart or a second line, and 2x2 and larger draw much what the pages do. Built from the pages' own pieces (Caption,
// Figure, Meter, AreaChart, Sparkline, Heatmap, Cover...), in the pages' colors.

/// The tile's proportions, which decide its layout.
enum TileShape {
    case unit  // 1x1
    case wide  // 2x1, 3x1
    case strip  // 4x1 and wider
    case square  // 2x2
    case banner  // 4x2 and wider
    case page  // 4x4

    init(_ span: BoardSpan) {
        switch (span.columns, span.rows) {
        case (1, 1): self = .unit
        case (let c, 1): self = c >= 4 ? .strip : .wide
        case (let c, 2): self = c >= 4 ? .banner : .square
        case (1, _): self = .square
        default: self = span.columns >= 4 ? .page : .square
        }
    }

    var isRow: Bool { self == .wide || self == .strip }
    var isBig: Bool { self == .square || self == .banner || self == .page }
}

/// A tile: its panel, and the kind's view inside it.
struct TileView: View {
    let tile: BoardTile
    let span: BoardSpan
    let entry: BoardEntry
    let size: CGSize

    static let radius: CGFloat = 12

    var body: some View {
        let shape = TileShape(span)
        let bare = tile.kind == "photo" || tile.kind == "empty" || (tile.kind == "now-playing" && shape == .unit)
        let pad: CGFloat = shape == .unit ? 8 : 10
        Group {
            if tile.kind == "empty" {
                Color.clear
            } else if let feed = entry.base.feed {
                content(feed, shape, CGSize(width: size.width - (bare ? 0 : 2 * pad), height: size.height - (bare ? 0 : 2 * pad)))
                    .padding(bare ? 0 : pad)
            } else {
                Color.clear
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(tile.kind == "empty" ? Color.clear : Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }

    @ViewBuilder
    private func content(_ feed: WidgetFeed, _ shape: TileShape, _ inner: CGSize) -> some View {
        let date = entry.date
        switch tile.kind {
        case "clock": ClockTile(date: date, feed: feed, shape: shape,
                                 timeOnly: entry.board.tiles.contains { $0.kind == "date" })
        case "date": DateTile(date: date, feed: feed, shape: shape)
        case "weather": WeatherTile(weather: feed.weather, shape: shape)
        case "meter": MeterTile(meter: entry.meter(tile.argument), now: date, shape: shape)
        case "agents-summary" where feed.activityComplete == false,
             "agent-list" where feed.activityComplete == false && feed.sessions.allSatisfy({ $0.state == "idle" }):
            TileQuiet(title: Words.t("AGENTS"), message: feed.sessions.isEmpty
                      ? Words.t("Activity unavailable") : Words.t("Partial activity"), shape: shape)
        case "agents-summary": AgentsSummaryTile(sessions: feed.sessions, shape: shape)
        case "agent-list": AgentListTile(sessions: feed.sessions, now: date, shape: shape, height: inner.height)
        case "tokens-today", "tokens-heatmap":
            if let usage = feed.currentTokens(at: date) {
                if tile.kind == "tokens-today" {
                    TokensTodayTile(tokens: usage, shape: shape)
                } else {
                    HeatmapTile(tokens: usage, shape: shape, size: inner)
                }
            } else {
                TileQuiet(title: "TOKENS", message: feed.usageChecked == true || feed.tokens != nil
                          ? Words.t("Usage unavailable") : Words.t("Counting"), shape: shape)
            }
        case "cpu", "gpu", "memory", "temperature": GaugeTile(kind: tile.kind, system: feed.system, shape: shape)
        case "storage": StorageTile(system: feed.system, shape: shape)
        case "battery": BatteryTile(battery: feed.battery, shape: shape)
        case "network": NetworkTile(system: feed.system, shape: shape)
        case "ticker": TickerTile(market: entry.quote(tile.argument), symbol: tile.argument ?? "", shape: shape)
        case "now-playing": NowPlayingTile(track: feed.track, cover: entry.base.cover, shape: shape, size: inner)
        case "photo": PhotoTile(photo: entry.base.photo, taken: feed.photo?.taken, locale: feed.locale, shape: shape)
        default: TileQuiet(title: tile.kind.uppercased(), message: Words.t("Unknown tile"), shape: shape)
        }
    }
}

// MARK: shared pieces

/// A tile's small capitals: shrinks a little rather than cutting a long one off.
struct TileCaption: View {
    let text: String
    var color = Palette.secondary
    var size: CGFloat = 9

    init(_ text: String, color: Color = Palette.secondary, size: CGFloat = 9) {
        (self.text, self.color, self.size) = (text, color, size)
    }

    var body: some View {
        Text(text)
            .font(.dash(size, .heavy))
            .kerning(Words.spacedCapitals ? 0.8 : 0)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
    }
}

/// A tile with nothing to show now: its caption, and a word on why.
struct TileQuiet: View {
    let title: String
    let message: String
    let shape: TileShape
    var symbol: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TileCaption(title)
            Spacer(minLength: 0)
            if let symbol, shape != .unit {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Palette.faint)
            }
            Text(message)
                .font(.dash(shape == .unit ? 11 : 13, .semibold))
                .foregroundStyle(Palette.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A line drawn at the first of `sizes` at which it fits the width, rather than cut short with "…" (a Text's own
/// minimumScaleFactor gave up and truncated when a figure was within a point or two of fitting).
struct Fit<Content: View>: View {
    let sizes: [CGFloat]
    let make: (CGFloat) -> Content

    init(_ size: CGFloat, down to: CGFloat = 0.6, @ViewBuilder _ make: @escaping (CGFloat) -> Content) {
        sizes = stride(from: 1.0, through: to - 0.001, by: -0.1).map { (size * $0).rounded() }
        self.make = make
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(sizes, id: \.self) { make($0).fixedSize() }
        }
    }
}

/// A one-line text at the largest size up to `size` that fits.
func fitText(_ text: String, _ size: CGFloat, _ weight: Font.Weight = .bold, _ color: Color = Palette.text,
             down to: CGFloat = 0.6) -> some View {
    Fit(size, down: to) { s in
        Text(text).font(.dash(s, weight)).monospacedDigit().foregroundStyle(color).lineLimit(1)
    }
}

// MARK: clock and date

struct ClockTile: View {
    let date: Date
    let feed: WidgetFeed
    let shape: TileShape
    /// The board has a date tile too: the day is said there, so here the time takes its room.
    var timeOnly = false

    var body: some View {
        Group {
            switch shape {
            case .unit:
                VStack(alignment: .leading, spacing: 0) {
                    if timeOnly {
                        time(30).frame(maxHeight: .infinity)
                    } else {
                        time(24)
                        Spacer(minLength: 0)
                        day(11)
                    }
                }
            case .wide:
                VStack(alignment: .leading, spacing: 0) {
                    if timeOnly {
                        time(46).frame(maxHeight: .infinity)
                    } else {
                        time(36)
                        Spacer(minLength: 0)
                        day(13)
                    }
                }
            case .strip:
                HStack(alignment: .center) {
                    time(timeOnly ? 46 : 40)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 3) {
                        if !timeOnly { day(15) }
                        WeatherLine(weather: feed.weather, size: timeOnly ? 17 : 15)
                    }
                }
            case .square:
                VStack(alignment: .leading, spacing: 2) {
                    time(timeOnly ? 52 : 44)
                    if !timeOnly { day(15) }
                    Spacer(minLength: 0)
                    WeatherLine(weather: feed.weather, size: 16)
                }
            default:
                VStack(alignment: .leading, spacing: 4) {
                    time(timeOnly ? 80 : 68)
                    if !timeOnly { day(19) }
                    Spacer(minLength: 0)
                    HStack(alignment: .lastTextBaseline) {
                        WeatherLine(weather: feed.weather, size: 19)
                        Spacer(minLength: 8)
                        if let w = feed.weather { WeatherRange(weather: w, size: 12, stacked: true) }
                    }
                }
            }
        }
        .environment(\.timeZone, feed.zone)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func time(_ size: CGFloat) -> some View {
        feed.clockText(at: date)
            .font(.dash(size))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .environment(\.locale, Locale(identifier: feed.use24h ? "en-GB" : "en-US"))
            .padding(.top, -size * 0.1)
    }

    private func day(_ size: CGFloat) -> some View {
        feed.clockText(at: date, day: true)
            .font(.dash(size, .semibold))
            .foregroundStyle(Palette.secondary)
            .environment(\.locale, feed.locale)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// The day as a desk calendar: the weekday over the day's number; wider, the month and the week's number beside it.
struct DateTile: View {
    let date: Date
    let feed: WidgetFeed
    let shape: TileShape

    var body: some View {
        let red = Palette.down
        Group {
            if shape == .unit {
                VStack(alignment: .leading, spacing: 0) {
                    TileCaption(text(.dateTime.weekday(.wide)).uppercased(), color: red)
                    dayNumber(30, small: 12)
                    Spacer(minLength: 0)
                    TileCaption(text(.dateTime.month(.abbreviated)).uppercased())
                }
            } else {
                // The words on the left, where every tile starts its text; the day's number at the right edge, whole:
                // on a two-digit day it is the month that gives way.
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        TileCaption(text(.dateTime.weekday(.wide)).uppercased(), color: red, size: 10)
                        Text(text(.dateTime.month(.wide).year()))
                            .font(.dash(13, .semibold)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
                        Text(Words.t("Week %@", week))
                            .font(.dash(11, .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    dayNumber(40, small: 15).fixedSize().layoutPriority(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The day's number large, and what the language puts after it ("日") small beside it: at the number's size it
    /// took a two-digit day's room, and the number was cut off.
    private func dayNumber(_ size: CGFloat, small: CGFloat) -> some View {
        let day = text(.dateTime.day())
        let number = String(day.prefix { $0.isNumber })
        let rest = day.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        return HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(number.isEmpty ? day : number).font(.dash(size)).monospacedDigit()
            if !number.isEmpty, !rest.isEmpty { Text(rest).font(.dash(small, .semibold)) }
        }
        .foregroundStyle(Palette.text)
        .lineLimit(1)
    }

    private var week: Int {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = feed.zone
        return calendar.component(.weekOfYear, from: date)
    }

    private func text(_ format: Date.FormatStyle) -> String {
        var f = format
        f.timeZone = feed.zone
        f.locale = feed.locale
        return date.formatted(f)
    }
}

// MARK: weather

struct WeatherTile: View {
    let weather: WidgetFeed.Weather?
    let shape: TileShape

    var body: some View {
        if let w = weather {
            let temp = "\(Int(w.temperature.rounded()))°"
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        Image(systemName: w.symbol).symbolRenderingMode(.multicolor).font(.system(size: 20))
                        Spacer(minLength: 0)
                        Text(temp).font(.dash(24)).foregroundStyle(Palette.text).lineLimit(1)
                    }
                case .wide, .strip:
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: w.symbol).symbolRenderingMode(.multicolor).font(.system(size: 30))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(temp).font(.dash(26)).foregroundStyle(Palette.text).lineLimit(1)
                            range(w, 11)
                        }
                        Spacer(minLength: 0)
                        if shape == .strip { humidity(w, 15) }
                    }
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top) {
                            Image(systemName: w.symbol).symbolRenderingMode(.multicolor).font(.system(size: 34))
                            Spacer(minLength: 0)
                            if !w.place.isEmpty { TileCaption(w.place.uppercased(), size: 9) }
                        }
                        Spacer(minLength: 0)
                        Text(temp).font(.dash(42)).foregroundStyle(Palette.text).lineLimit(1)
                        range(w, 12)
                        HStack(spacing: 10) {
                            humidity(w, 12)
                            if let rain = w.rainChance {
                                Label("\(Int(rain.rounded()))%", systemImage: "umbrella.fill")
                                    .font(.dash(12, .semibold)).foregroundStyle(Palette.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: Words.t("WEATHER"), message: Words.t("No place set"), shape: shape)
        }
    }

    @ViewBuilder
    private func range(_ w: WidgetFeed.Weather, _ size: CGFloat) -> some View {
        if let high = w.high, let low = w.low {
            Text("↑\(Int(high.rounded()))°  ↓\(Int(low.rounded()))°")
                .font(.dash(size, .semibold)).foregroundStyle(Palette.secondary).lineLimit(1)
        }
    }

    private func humidity(_ w: WidgetFeed.Weather, _ size: CGFloat) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "drop.fill").font(.system(size: size * 0.8)).foregroundStyle(Palette.humidity(w.humidity))
            Text("\(Int(w.humidity.rounded()))%").font(.dash(size, .semibold)).foregroundStyle(Palette.text)
        }
        .lineLimit(1)
    }
}

// MARK: meters

extension BoardMeter {
    /// A new period needs its own observation.
    func at(_ now: Date) -> BoardMeter {
        guard let resetsAt, now >= resetsAt else { return self }
        var m = self
        m.rolled = true
        return m
    }

    /// The share of the window gone by, 0 to 1: where an even pace would be.
    func elapsed(_ now: Date) -> Double? {
        guard !rolled, let resetsAt, length > 0 else { return nil }
        return min(1, max(0, 1 - resetsAt.timeIntervalSince(now) / length))
    }

    /// When it runs out at the pace so far, if before the reset.
    func runsOut(_ now: Date) -> Date? {
        guard !rolled else { return nil }
        return Meter.exhaustion(used: (100 - left) / 100, period: length, resets: resetsAt, reported: updated, now: now)
    }

    /// Green; amber under 20% left or running out before the reset; red under 10%: the limits page's rule.
    func color(_ now: Date) -> Color {
        if rolled { return Palette.idle }
        return left < 10 ? Palette.down : left < 20 || runsOut(now) != nil ? Palette.waiting : Palette.up
    }

    var title: String { label }

    /// "Resets in 1h 42m", "Runs out Fri 14:00".
    func note(_ now: Date, short: Bool = false) -> String? {
        if rolled { return Words.t("Awaiting fresh usage") }
        let out = runsOut(now)
        guard let date = out ?? resetsAt else { return nil }
        let wait = date.timeIntervalSince(now)
        let at = date.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(Words.timeLocale))
        if wait < 86400 {
            let span = Words.duration(wait)
            if short { return out != nil ? Words.t("[short] Runs out in %@", span) : Words.t("[short] Resets in %@", span) }
            return out != nil ? Words.t("Runs out in %@", span) : Words.t("Resets in %@", span)
        }
        if short { return out != nil ? Words.t("[short] Runs out %@", at) : Words.t("[short] Resets %@", at) }
        return out != nil ? Words.t("Runs out %@", at) : Words.t("Resets %@", at)
    }
}

extension BoardEntry {
    /// The meter a tile names, or the one closest to running out ("2", "3": the second, third closest).
    func meter(_ id: String?) -> BoardMeter? {
        let all = meters.map { $0.at(date) }
        let id = id ?? ""
        if id.isEmpty || Int(id) != nil {
            let n = max(1, Int(id) ?? 1)
            let sorted = all.sorted { $0.left < $1.left }
            return sorted.count >= n ? sorted[n - 1] : nil
        }
        return all.first { $0.id == id }
    }
}

/// What is left as a bar in the alert colors, with a white tick where an even pace would leave it.
struct TileMeterBar: View {
    let meter: BoardMeter
    let now: Date
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.faint)
                Capsule().fill(meter.color(now)).frame(width: max(height, w * meter.left / 100)).widgetAccentable().opacity(meter.rolled ? 0 : 1)
                if let elapsed = meter.elapsed(now) {
                    Rectangle().fill(.white).frame(width: 2, height: height + 4)
                        .offset(x: min(w - 2, max(0, w * (1 - elapsed) - 1)))
                }
            }
        }
        .frame(height: height)
    }
}

struct MeterTile: View {
    let meter: BoardMeter?
    let now: Date
    let shape: TileShape

    var body: some View {
        if let m = meter {
            let color = m.color(now)
            let figureColor = color == Palette.up ? Palette.text : color
            let figure = m.rolled ? "—" : m.figure ?? "\(Int(m.left.rounded()))%"
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(m.name)
                        TileCaption(m.title, color: Palette.idle)
                        Spacer(minLength: 0)
                        fitText(figure, 22, .bold, figureColor, down: 0.5)
                        TileMeterBar(meter: m, now: now, height: 4).padding(.top, 2)
                    }
                case .wide:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(m.name + " · " + m.title)
                        Spacer(minLength: 0)
                        HStack(alignment: .lastTextBaseline, spacing: 6) {
                            Text(figure).font(.dash(26)).monospacedDigit().foregroundStyle(figureColor).lineLimit(1)
                                .fixedSize()
                            Spacer(minLength: 0)
                            if let note = m.note(now) { noteText(note, m, 10, lines: 2).multilineTextAlignment(.trailing) }
                        }
                        TileMeterBar(meter: m, now: now, height: 5).padding(.top, 3)
                    }
                case .strip:
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            TileCaption(m.name, size: 10)
                            TileCaption(m.title, color: Palette.idle, size: 10)
                        }
                        .frame(width: 70, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            TileMeterBar(meter: m, now: now, height: 6)
                            if let note = m.note(now) { noteText(note, m, 11) }
                        }
                        Text(figure).font(.dash(28)).monospacedDigit().foregroundStyle(figureColor).lineLimit(1).fixedSize()
                    }
                    .frame(maxHeight: .infinity)
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        TileCaption(m.name, size: 10)
                        TileCaption(m.title, color: Palette.idle, size: 10)
                        Spacer(minLength: 0)
                        // Fit, not minimumScaleFactor: that cut a balance short ("$12....") a point or two from fitting.
                        fitText(figure, shape == .square ? 44 : 60, .bold, figureColor, down: 0.4)
                        TileMeterBar(meter: m, now: now, height: 7)
                        if let note = m.note(now) { noteText(note, m, 11, lines: 2) }
                        if let elapsed = m.elapsed(now), !m.rolled {
                            let even = Int((100 * (1 - elapsed)).rounded())
                            Text(Words.t("Even pace: %@%% left", even))
                                .font(.dash(10, .medium)).foregroundStyle(Palette.idle).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: Words.t("PLAN LIMIT"), message: Words.t("Not reported"), shape: shape)
        }
    }

    private func noteText(_ note: String, _ m: BoardMeter, _ size: CGFloat, lines: Int = 1) -> some View {
        Text(note)
            .font(.dash(size, .medium))
            .foregroundStyle(m.runsOut(now) != nil ? Palette.waiting : Palette.secondary)
            .lineLimit(lines)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: agents


struct AgentsSummaryTile: View {
    let sessions: [WidgetFeed.Session]
    let shape: TileShape

    var body: some View {
        let counts = WidgetFeed.Session.summary(sessions)
        if counts.isEmpty {
            let idle = sessions.filter { $0.state == "idle" }.count
            TileQuiet(title: Words.t("AGENTS"),
                      message: idle > 0 ? Words.t("%@ idle", idle) : Words.t("[tile] No sessions"),
                      shape: shape, symbol: "moon.zzz")
        } else {
            Group {
                switch shape {
                case .unit:
                    let (state, n) = counts[0]
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(Words.t("AGENTS"))
                        Spacer(minLength: 0)
                        Text("\(n)").font(.dash(28)).foregroundStyle(Palette.state(state)).lineLimit(1)
                        TileCaption(Words.state(state), color: Palette.state(state))
                    }
                case .wide, .strip:
                    HStack(alignment: .center, spacing: 0) {
                        ForEach(counts, id: \.0) { state, n in
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(n)").font(.dash(24)).foregroundStyle(n > 0 ? Palette.state(state) : Palette.faint)
                                TileCaption(short(state), color: n > 0 ? Palette.state(state) : Palette.idle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: .infinity)
                default:
                    let top = sessions.filter { $0.state == counts[0].0 }.max { $0.since < $1.since }
                    VStack(alignment: .leading, spacing: 6) {
                        TileCaption(Words.t("AGENTS"), size: 10)
                        ForEach(counts, id: \.0) { state, n in
                            HStack(alignment: .center, spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(n > 0 ? Palette.state(state) : Palette.faint)
                                    .frame(width: 4, height: 18)
                                Text("\(n)").font(.dash(20)).foregroundStyle(n > 0 ? Palette.text : Palette.idle)
                                    .frame(minWidth: 18, alignment: .leading)
                                TileCaption(Words.state(state), color: n > 0 ? Palette.state(state) : Palette.idle, size: 10)
                            }
                        }
                        Spacer(minLength: 0)
                        if let top {
                            Text(top.name).font(.dash(12, .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// One word a state, for three columns in 140 points.
    private func short(_ state: String) -> String {
        switch state {
        case "waiting": Words.t("YOU")
        case "working": Words.t("WORK")
        case "done": Words.t("DONE")
        default: Words.state(state)
        }
    }
}

struct AgentListTile: View {
    let sessions: [WidgetFeed.Session]
    let now: Date
    let shape: TileShape
    let height: CGFloat

    var body: some View {
        let active = sessions.filter { $0.state != "idle" }
            .sorted(by: WidgetFeed.Session.comesFirst)
        let idle = WidgetPages.read().showIdle == false ? [] : sessions.filter { $0.state == "idle" }.sorted { $0.since > $1.since }
        let all = active + idle
        if all.isEmpty {
            TileQuiet(title: Words.t("AGENTS"), message: Words.t("[tile] No sessions"), shape: shape, symbol: "moon.zzz")
        } else {
            let rowHeight: CGFloat = 30, gap: CGFloat = 8
            let fit = max(1, Int((height + gap) / (rowHeight + gap)))
            let more = all.count - fit
            // The last row says how many more, where they do not all fit.
            let shown = Array(all.prefix(more > 0 ? max(1, fit - 1) : fit))
            VStack(alignment: .leading, spacing: gap) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, s in
                    TileSessionRow(session: s, now: now, wide: shape == .strip || shape == .banner || shape == .page)
                        .frame(height: rowHeight)
                        .opacity(s.state == "idle" ? 0.55 : 1)
                }
                if more > 0, fit > 1 {
                    Text(Words.t("%@ more", all.count - shown.count))
                        .font(.dash(11, .medium)).foregroundStyle(Palette.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// A session in two short lines: its name; its state and for how long (and, where wide, what it does and where).
struct TileSessionRow: View {
    let session: WidgetFeed.Session
    let now: Date
    var wide = false

    var body: some View {
        let color = Palette.state(session.state)
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4).widgetAccentable()
            VStack(alignment: .leading, spacing: 1) {
                ViewThatFits(in: .horizontal) {
                    Text(session.name).font(.dash(13)).fixedSize()
                    Text(session.name).font(.dash(12)).fixedSize()
                    Text(session.name).font(.dash(11))  // still too long: cut, with "…"
                }
                .foregroundStyle(Palette.text)
                HStack(spacing: 5) {
                    Text(Words.state(session.state)).font(.dash(10, .heavy)).foregroundStyle(color).fixedSize()
                    Text(([Words.duration(now.timeIntervalSince(session.since))]
                        + (wide ? [session.detail, session.project].compactMap { $0 }.filter { !$0.isEmpty } : []))
                        .joined(separator: " · "))
                        .font(.dash(10, .medium)).foregroundStyle(Palette.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if wide { TileCaption(session.kind.uppercased(), color: Palette.idle) }
        }
    }
}

// MARK: tokens

struct TokensTodayTile: View {
    let tokens: WidgetFeed.Tokens?
    let shape: TileShape

    var body: some View {
        if let t = tokens {
            let agents = t.measuredAgents
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(Words.t("[tile] TOKENS"))
                        Spacer(minLength: 0)
                        Text(t.today > 0 ? Words.tokens(t.today) : "—").font(.dash(22)).foregroundStyle(Palette.text).lineLimit(1)
                            .minimumScaleFactor(0.7)
                        TileCaption(Words.t("TODAY"), color: Palette.idle)
                    }
                case .wide, .strip:
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 0) {
                            TileCaption(Words.t("TOKENS TODAY"))
                            Spacer(minLength: 0)
                            Text(t.today > 0 ? Words.tokens(t.today) : "—").font(.dash(28)).foregroundStyle(Palette.text).lineLimit(1).fixedSize()
                        }
                        Spacer(minLength: 0)
                        if shape == .strip {
                            VStack(alignment: .trailing, spacing: 2) {
                                ForEach(Array(agents.prefix(3)), id: \.0) { agent, n in row(agent, n) }
                            }
                        } else {
                            // Name over number: side by side, two of them did not fit beside the figure in 140 points.
                            VStack(alignment: .trailing, spacing: 3) {
                                ForEach(Array(agents.prefix(2)), id: \.0) { agent, n in
                                    VStack(alignment: .trailing, spacing: 0) {
                                        TileCaption(agent.uppercased(), color: Palette.idle)
                                        Text(Words.tokens(n)).font(.dash(12)).monospacedDigit().foregroundStyle(Palette.text)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .fixedSize()
                        }
                    }
                default:
                    VStack(alignment: .leading, spacing: 3) {
                        TileCaption(Words.t("TOKENS TODAY"), size: 10)
                        Text(t.today > 0 ? Words.tokens(t.today) : "—").font(.dash(38)).foregroundStyle(Palette.text).lineLimit(1)
                        ForEach(Array(agents.prefix(3)), id: \.0) { agent, n in row(agent, n, leading: true) }
                        Spacer(minLength: 4)
                        WeekBars(days: Array(t.days.suffix(14)))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: "TOKENS", message: Words.t("Counting"), shape: shape)
        }
    }

    private func row(_ agent: String, _ n: Int, leading: Bool = false) -> some View {
        let name = agent == "week" ? Words.t("7 DAYS") : agent.uppercased()
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            TileCaption(name, color: Palette.idle)
            if leading { Spacer(minLength: 4) }
            Text(Words.tokens(n)).font(.dash(12)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1)
        }
        .fixedSize(horizontal: !leading, vertical: false)
    }
}

struct HeatmapTile: View {
    let tokens: WidgetFeed.Tokens?
    let shape: TileShape
    let size: CGSize

    private func summary(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            TileCaption(name, color: Palette.idle)
            Text(value).font(.dash(13)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1)
        }
        .fixedSize()
    }

    var body: some View {
        if let t = tokens {
            let caption = shape.isBig
            let height = size.height - (caption ? 16 : 0)
            // As many weeks as fit at the cell size the height gives, up to the 20 the feed has.
            let cell = (height - 18) / 7
            let room = shape == .strip ? size.width * 0.6 : size.width
            let weeks = max(1, min(t.days.count / 7, Int((room + 3) / (cell + 3))))
            VStack(alignment: .leading, spacing: 4) {
                if caption {
                    HStack {
                        TileCaption(Words.t("TOKENS · %lld WEEKS", weeks), size: 10)
                        Spacer(minLength: 4)
                        Text(Words.t("streak %@ d", t.streak))
                            .font(.dash(10, .semibold)).foregroundStyle(Palette.secondary).lineLimit(1)
                    }
                }
                if shape == .strip {
                    // A strip's height allows small cells only, and 20 weeks of them fill half its width: the figures beside.
                    HStack(alignment: .center, spacing: 12) {
                        Heatmap(tokens: t, weeks: weeks).frame(width: CGFloat(weeks) * (cell + 3))
                        VStack(alignment: .leading, spacing: 2) {
                            TileCaption(Words.t("TOKENS · %lld WEEKS", weeks))
                            summary(Words.t("7 DAYS"), Words.tokens(t.week))
                            summary(Words.t("STREAK"), Words.t("%@ d", t.streak))
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    Heatmap(tokens: t, weeks: weeks)
                }
            }
        } else {
            TileQuiet(title: "TOKENS", message: Words.t("Counting"), shape: shape)
        }
    }
}

// MARK: system

/// CPU, GPU, memory or temperature: a figure in its color, and its bar or its last 10 minutes.
struct GaugeTile: View {
    let kind: String
    let system: WidgetFeed.System?
    let shape: TileShape

    private struct Reading {
        let title: String
        let value: String
        let unit: String
        let level: Double?
        let color: Color
        let history: [Double?]?
        let maximum: Double
        let note: String?
    }

    private func reading(_ s: WidgetFeed.System) -> Reading? {
        switch kind {
        case "cpu":
            return Reading(title: "CPU", value: s.cpu.map { "\(Int(($0 * 100).rounded()))" } ?? "–", unit: "%", level: s.cpu,
                           color: Palette.quality(s.cpu, fair: 0.6, poor: 0.85), history: s.cpuHistory, maximum: 1,
                           note: Words.t("load %@", String(format: "%.1f", s.load)) + " · " + Words.t("%lld cores", s.cores))
        case "gpu":
            guard let gpu = s.gpu else { return nil }
            return Reading(title: "GPU", value: "\(Int((gpu * 100).rounded()))", unit: "%", level: gpu,
                           color: Palette.quality(gpu, fair: 0.6, poor: 0.85), history: nil, maximum: 1, note: nil)
        case "memory":
            let color = s.pressure >= 4 ? Palette.down : s.pressure >= 2 ? Palette.waiting : Palette.up
            return Reading(title: Words.t("MEMORY"), value: "\(Int((s.memory * 100).rounded()))", unit: "%", level: s.memory,
                           color: color, history: s.memoryHistory, maximum: 1,
                           note: Words.bytes(s.memoryUsed) + " / " + Words.bytes(s.memoryTotal))
        default:
            guard let t = s.temperature else { return nil }
            let state = [Words.t("nominal"), Words.t("fair"), Words.t("serious"), Words.t("critical")]
            return Reading(title: Words.t("TEMP"), value: "\(Int(t.rounded()))°", unit: "", level: t / 110,
                           color: Palette.quality(t, fair: 70, poor: 90), history: s.temperatureHistory, maximum: 110,
                           note: Words.t("thermal %@", state[min(3, max(0, s.thermal))]))
        }
    }

    var body: some View {
        if let s = system, let r = reading(s) {
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(r.title)
                        Spacer(minLength: 0)
                        Figure(value: r.value, unit: r.unit, size: 24, color: r.color)
                        if let level = r.level { FillBar(value: level, color: r.color, height: 4).padding(.top, 3) }
                    }
                case .wide, .strip:
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            TileCaption(r.title)
                            Figure(value: r.value, unit: r.unit, size: 26, color: r.color).fixedSize()
                        }
                        if let history = r.history, history.contains(where: { $0 != nil }) {
                            AreaChart(values: history, maximum: r.maximum, color: r.color)
                        } else if let level = r.level {
                            FillBar(value: level, color: r.color, height: 6)
                        }
                    }
                    .frame(maxHeight: .infinity)
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        TileCaption(r.title, size: 10)
                        Figure(value: r.value, unit: r.unit, size: 36, color: r.color)
                        if let history = r.history, history.contains(where: { $0 != nil }) {
                            AreaChart(values: history, maximum: r.maximum, color: r.color).frame(maxHeight: .infinity)
                        } else {
                            Spacer(minLength: 0)
                            if let level = r.level { FillBar(value: level, color: r.color, height: 6) }
                        }
                        if let note = r.note {
                            Text(note).font(.dash(10, .medium)).foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let title = ["cpu": "CPU", "gpu": "GPU", "memory": Words.t("MEMORY")][kind] ?? Words.t("TEMP")
            TileQuiet(title: title, message: Words.t("No reading"), shape: shape)
        }
    }
}

struct StorageTile: View {
    let system: WidgetFeed.System?
    let shape: TileShape

    var body: some View {
        if let s = system, let main = s.volumes.first(where: { $0.isInternal }) ?? s.volumes.first {
            let color = Palette.quality(main.used, fair: 0.8, poor: 0.92)
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(Words.t("STORAGE"))
                        Spacer(minLength: 0)
                        Figure(value: "\(Int((main.used * 100).rounded()))", unit: "%", size: 24, color: color)
                        FillBar(value: main.used, color: color, height: 4).padding(.top, 3)
                    }
                case .wide, .strip:
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            TileCaption(Words.t("STORAGE"))
                            Spacer(minLength: 4)
                            Figure(value: "\(Int((main.used * 100).rounded()))", unit: "%", size: 18, color: color).fixedSize()
                        }
                        Spacer(minLength: 0)
                        FillBar(value: main.used, color: color, height: 5)
                        Text(Words.t("%@ free of %@", Words.bytes(main.free), Words.bytes(main.total)))
                            .font(.dash(10, .medium)).foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                default:
                    VStack(alignment: .leading, spacing: 8) {
                        TileCaption(Words.t("STORAGE"), size: 10)
                        ForEach(Array(s.volumes.prefix(shape == .square ? 2 : 4).enumerated()), id: \.offset) { _, v in
                            let c = Palette.quality(v.used, fair: 0.8, poor: 0.92)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(v.isInternal ? Words.t("This Mac") : v.name)
                                        .font(.dash(12)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.8)
                                    Spacer(minLength: 4)
                                    Text(Words.percent(v.used)).font(.dash(12)).monospacedDigit().foregroundStyle(c)
                                }
                                FillBar(value: v.used, color: c, height: 4)
                                Text(Words.t("%@ free", Words.bytes(v.free)))
                                    .font(.dash(10, .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: Words.t("STORAGE"), message: Words.t("No reading"), shape: shape)
        }
    }
}

struct BatteryTile: View {
    let battery: WidgetFeed.Battery?
    let shape: TileShape

    var body: some View {
        if let b = battery {
            let color = BatteryStyle.color(b)
            let figure = Figure(value: "\(Int((b.level * 100).rounded()))", unit: b.charging ? "%⚡" : "%",
                                size: shape == .unit ? 24 : 26, color: color)
            Group {
                if shape == .unit {
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(Words.t("BATTERY"))
                        Spacer(minLength: 0)
                        figure
                        Text(note(b)).font(.dash(10, .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            TileCaption(Words.t("BATTERY"))
                            Spacer(minLength: 4)
                            if b.lowPower { TileCaption(Words.t("LOW POWER"), color: Palette.waiting) }
                        }
                        Spacer(minLength: 0)
                        HStack(alignment: .lastTextBaseline) {
                            figure.fixedSize()
                            Spacer(minLength: 4)
                            Text(BatteryStyle.note(b)).font(.dash(11, .medium)).foregroundStyle(Palette.secondary)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        FillBar(value: b.level, color: color, height: 5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: Words.t("BATTERY"), message: Words.t("No battery"), shape: shape)
        }
    }

    /// The unit tile's note, short enough for 55 points: "5h 12m", "charging".
    private func note(_ b: WidgetFeed.Battery) -> String {
        if !b.charging, !b.onPower, let m = b.minutesLeft { return Words.duration(Double(m) * 60) }
        return BatteryStyle.note(b)
    }
}

struct NetworkTile: View {
    let system: WidgetFeed.System?
    let shape: TileShape

    var body: some View {
        if let s = system {
            Group {
                if shape == .unit {
                    VStack(alignment: .leading, spacing: 1) {
                        TileCaption(Words.t("NETWORK"))
                        Spacer(minLength: 0)
                        line("↓", s.download, Palette.working, 12)
                        line("↑", s.upload, Palette.waiting, 12)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        TileCaption(Words.t("NETWORK"))
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            line("↓", s.download, Palette.working, 17).frame(maxWidth: .infinity, alignment: .leading)
                            line("↑", s.upload, Palette.waiting, 17).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: Words.t("NETWORK"), message: Words.t("No reading"), shape: shape)
        }
    }

    private func line(_ arrow: String, _ rate: Double?, _ color: Color, _ size: CGFloat) -> some View {
        Fit(size, down: 0.6) { s in
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(arrow).font(.dash(s)).foregroundStyle(color)
                Text(rate.map { Words.bytes($0) } ?? "–").font(.dash(s)).monospacedDigit().foregroundStyle(Palette.text)
                Text("/s").font(.dash(s * 0.65, .semibold)).foregroundStyle(Palette.secondary)
            }
            .lineLimit(1)
        }
    }
}

// MARK: markets

extension BoardEntry {
    /// A ticker tile's price: the one fetched for its symbol, or for an empty symbol the feed's first.
    func quote(_ symbol: String?) -> WidgetFeed.Market? {
        let key = (symbol ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        if key.isEmpty { return base.feed?.markets.first }
        return quotes[key]
    }
}

struct TickerTile: View {
    let market: WidgetFeed.Market?
    let symbol: String
    let shape: TileShape

    var body: some View {
        if let m = market {
            let color = m.change >= 0 ? Palette.up : Palette.down
            let change = String(format: "%+.2f%%", m.change * 100)
            Group {
                switch shape {
                case .unit:
                    VStack(alignment: .leading, spacing: 0) {
                        TileCaption(m.symbol, color: Palette.text, size: 10)
                        Spacer(minLength: 0)
                        fitText(Words.price(m.price), 18, down: 0.5)
                        Text(change).font(.dash(11)).monospacedDigit().foregroundStyle(color).lineLimit(1)
                    }
                case .wide, .strip:
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            TileCaption(m.symbol, color: Palette.text, size: 11)
                            fitText(Words.price(m.price), 20, down: 0.5)
                            Text(change).font(.dash(11)).monospacedDigit().foregroundStyle(color).lineLimit(1)
                        }
                        .layoutPriority(1)
                        Sparkline(values: m.spark, color: color).frame(maxHeight: 34)
                    }
                    .frame(maxHeight: .infinity)
                default:
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            TileCaption(m.symbol, color: Palette.text, size: 13)
                            Spacer(minLength: 4)
                            if let currency = m.currency { TileCaption(currency) }
                        }
                        if let name = m.name {
                            Text(name).font(.dash(11, .medium)).foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Sparkline(values: m.spark, color: color).frame(maxHeight: .infinity).padding(.vertical, 4)
                        fitText(Words.price(m.price), 26, down: 0.5)
                        Text(change).font(.dash(13)).monospacedDigit().foregroundStyle(color)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TileQuiet(title: symbol.isEmpty ? Words.t("TICKER") : symbol.uppercased(),
                      message: Words.t("No price yet"), shape: shape)
        }
    }
}

// MARK: music and photos

struct NowPlayingTile: View {
    let track: WidgetFeed.Track?
    let cover: NSImage?
    let shape: TileShape
    let size: CGSize

    var body: some View {
        if let track {
            Group {
                switch shape {
                case .unit:
                    // The cover edge to edge, and how far into the track along its foot.
                    ZStack(alignment: .bottom) {
                        Cover(image: cover, size: max(size.width, size.height))
                            .frame(width: size.width, height: size.height).clipped()
                        TrackProgress(track: track).padding(.horizontal, 8).padding(.bottom, 7)
                    }
                case .wide:
                    HStack(spacing: 8) {
                        Cover(image: cover, size: size.height)
                        VStack(alignment: .leading, spacing: 2) {
                            title(track, 13)
                            artist(track, 11)
                            Spacer(minLength: 0)
                            TrackProgress(track: track)
                        }
                    }
                case .strip:
                    HStack(spacing: 10) {
                        Cover(image: cover, size: size.height)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                fitText(track.title, 15, down: 0.7)
                                fitText(track.artist, 13, .medium, Palette.secondary, down: 0.7)
                                Spacer(minLength: 0)
                            }
                            .clipped()
                            TrackProgress(track: track)
                        }
                    }
                case .square:
                    VStack(alignment: .leading, spacing: 2) {
                        Cover(image: cover, size: min(70, size.height * 0.5))
                        Spacer(minLength: 0)
                        title(track, 14)
                        artist(track, 12)
                        TrackProgress(track: track).padding(.top, 3)
                    }
                default:
                    HStack(alignment: .top, spacing: 12) {
                        Cover(image: cover, size: size.height)
                        VStack(alignment: .leading, spacing: 3) {
                            TileCaption(track.playing ? track.player.uppercased() : Words.t("PAUSED · %@", track.player.uppercased()), size: 10)
                            Text(track.title).font(.dash(18)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.8)
                            artist(track, 14)
                            Text(track.album).font(.dash(12, .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            TrackProgress(track: track, times: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if shape == .unit {
            ZStack {
                Palette.panel
                Image(systemName: "music.note").font(.system(size: 22)).foregroundStyle(Palette.faint)
            }
        } else {
            TileQuiet(title: Words.t("NOW PLAYING"), message: Words.t("Nothing playing"), shape: shape,
                      symbol: "music.note")
        }
    }

    private func title(_ t: WidgetFeed.Track, _ size: CGFloat) -> some View {
        fitText(t.title, size, down: 0.7).frame(maxWidth: .infinity, alignment: .leading).clipped()
    }

    private func artist(_ t: WidgetFeed.Track, _ size: CGFloat) -> some View {
        fitText(t.artist, size, .medium, Palette.secondary, down: 0.7).frame(maxWidth: .infinity, alignment: .leading).clipped()
    }
}

struct PhotoTile: View {
    let photo: NSImage?
    let taken: Date?
    let locale: Locale
    let shape: TileShape

    var body: some View {
        if let photo {
            ZStack(alignment: .bottomLeading) {
                Image(nsImage: photo).resizable().scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                if shape.isBig, let taken {
                    LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
                    Text(taken, format: .dateTime.year().month(.abbreviated).day())
                        .environment(\.locale, locale)
                        .font(.dash(12, .semibold)).foregroundStyle(.white).padding(10)
                }
            }
        } else {
            ZStack {
                Palette.panel
                Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Palette.faint)
            }
        }
    }
}
