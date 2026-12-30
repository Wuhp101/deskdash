import AppKit
import SwiftUI
import WidgetKit

// The dashboard's pages, redrawn for the widget sizes: each page is one view that lays itself out for the family.
// Sizes on macOS are 164 (small), 344x164 (medium), 344x344 (large) and 704x344 (extra large) points, read at
// arm's length rather than across the room, so the figures are smaller than the dock screen's and say more.

extension WidgetFamily {
    var isSmall: Bool { self == .systemSmall }
    var isWide: Bool { self == .systemMedium || self == .systemExtraLarge }
    var isTall: Bool { self == .systemLarge || self == .systemExtraLarge }
}

extension WidgetFeed {
    var zone: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? .current }
    // WidgetKit can defer a timeline reload. The wall clock and its date must not freeze at
    // the time of a page turn. Keep snapshots deterministic, including the settings previews.
    /// The time or the day, live. The entry's own text gives the size and the live one is drawn over it: archiving a
    /// widget, macOS 27.3 can measure a live text as infinitely wide, and one such text among a page's rows gives every
    /// bar on it an invalid place, which SwiftUI answers by ending the whole widget process (a blank widget).
    @ViewBuilder
    func clockText(at date: Date, day: Bool = false) -> some View {
        let style = clockStyle(day: day)
        let still = Text(date, format: style)
        #if SNAPSHOT
        if SnapshotClock.wide {
            still.hidden().overlay(alignment: .topLeading) { SnapshotClock.Endless() { Color.clear } }
        } else {
            still
        }
        #elseif WIDGET_PREVIEW
        still
        #else
        if #available(macOS 15, *) {
            still.hidden().overlay(alignment: .topLeading) { Text(.currentDate, format: style) }
        } else {
            still
        }
        #endif
    }

    private func clockStyle(day: Bool) -> Date.FormatStyle {
        var style: Date.FormatStyle = day ? .dateTime.weekday(.abbreviated).day().month(.abbreviated)
            : .dateTime.hour().minute()
        style.timeZone = zone
        style.locale = day ? locale : Locale(identifier: use24h ? "en-GB" : "en-US")
        return style
    }

    /// Dates and numbers in the words' language (its table's "@locale"), not the Mac's.
    var locale: Locale { Words.locale }
}

#if SNAPSHOT
/// For `snapshot --wide-clock`: the live clock as wide as macOS can measure it, which must not reach the page's layout.
enum SnapshotClock {
    nonisolated(unsafe) static var wide = false

    struct Endless: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            CGSize(width: CGFloat.infinity, height: 10)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
    }
}
#endif

// MARK: clock

/// The time, live; the date; the weather and the day's range; under them the Mac's load in a line. The extra large
/// size adds what is playing, or else what the agents are doing, in the middle. Another Mac's agent waiting for you
/// shows in amber (RemoteWaiting): above that in the large sizes, in the load's place in the medium one.
struct ClockPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 2) {
                    time(46)
                    dateText(13)
                    Spacer(minLength: 0)
                    WeatherLine(weather: feed.weather, size: 15)
                }
            case .systemMedium:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top) {
                        time(56)
                        Spacer(minLength: 6)
                        if let w = feed.weather { WeatherRange(weather: w, size: 12, stacked: true).padding(.top, 6) }
                    }
                    HStack(alignment: .firstTextBaseline) {
                        dateText(17)
                        Spacer(minLength: 8)
                        WeatherLine(weather: feed.weather, size: 17)
                    }
                    Spacer(minLength: 0)
                    // An agent on another Mac waiting for you takes the load's place until it is answered.
                    if RemoteWaiting.macs(feed, at: entry.date).isEmpty {
                        strip(big: false)
                    } else {
                        RemoteWaiting(feed: feed, now: entry.date, size: 15)
                    }
                }
            case .systemLarge:
                VStack(alignment: .leading, spacing: 4) {
                    time(92)
                    dateText(24)
                    WeatherLine(weather: feed.weather, size: 24).padding(.top, 2)
                    if let w = feed.weather { WeatherRange(weather: w, size: 15).padding(.top, 2) }
                    Spacer(minLength: 8)
                    RemoteWaiting(feed: feed, now: entry.date, size: 15).padding(.bottom, 6)
                    if let track = feed.track {
                        TrackLine(track: track, cover: entry.cover)
                    } else {
                        Glance(entry: entry, feed: feed)
                    }
                    Spacer(minLength: 8)
                    strip(big: false)
                }
            default:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            time(120)
                            dateText(26)
                        }
                        Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 6) {
                            WeatherLine(weather: feed.weather, size: 34)
                            if let w = feed.weather { WeatherRange(weather: w, size: 17) }
                        }
                        .padding(.top, 14)
                    }
                    Spacer(minLength: 0)
                    RemoteWaiting(feed: feed, now: entry.date, size: 17).padding(.bottom, 6)
                    if let track = feed.track {
                        TrackLine(track: track, cover: entry.cover)
                    } else {
                        Glance(entry: entry, feed: feed, wide: true)
                    }
                    Spacer(minLength: 0)
                    strip(big: true)
                }
            }
        }
        .environment(\.timeZone, feed.zone)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func time(_ size: CGFloat) -> some View {
        feed.clockText(at: entry.date)
            .font(.dash(size))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .environment(\.locale, Locale(identifier: feed.use24h ? "en-GB" : "en-US"))
            .padding(.top, family.isSmall ? 0 : -size * 0.12)
            .fixedSize()
    }

    @ViewBuilder
    private func strip(big: Bool) -> some View {
        if let system = feed.system {
            StatsStrip(system: system, battery: feed.battery, big: big)
        }
    }

    private func dateText(_ size: CGFloat) -> some View {
        feed.clockText(at: entry.date, day: true)
            .font(.dash(size, .semibold))
            .foregroundStyle(Palette.text)
            .environment(\.locale, feed.locale)
            .lineLimit(1)
    }
}

/// While nothing plays: what the agents are doing, and the meter closest to running out: the first group's (Claude's),
/// and in the extra large size the tightest other group's beside it.
struct Glance: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    var wide = false

    var body: some View {
        let groups = MeterGroup.all(entry)
        VStack(alignment: .leading, spacing: 10) {
            if feed.activityComplete == false {
                Caption(feed.sessions.isEmpty ? Words.t("Activity unavailable") : Words.t("Partial activity"))
            } else {
                AgentsLine(sessions: feed.sessions)
            }
            if !groups.isEmpty {
                HStack(spacing: 24) {
                    ForEach(Array(groups.prefix(wide ? 2 : 1).enumerated()), id: \.offset) { _, group in
                        let lead = group.lead  // its tightest, or the meter chosen in the app
                        HStack(spacing: 8) {
                            Caption(group.shortName.uppercased(), size: 10)
                            MiniRow(title: lead.meter.label ?? lead.meter.name, reading: lead)
                        }
                    }
                }
            }
        }
    }
}

/// Active session counts in the same priority order as the detail list.
struct AgentsLine: View {
    let sessions: [WidgetFeed.Session]

    var body: some View {
        let counts = WidgetFeed.Session.summary(sessions)
        if !counts.isEmpty {
            HStack(spacing: 18) {
                ForEach(counts, id: \.0) { state, n in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.state(state)).frame(width: 4, height: 18)
                        Text("\(n)").font(.dash(18)).foregroundStyle(Palette.text)
                        Text(Words.state(state)).font(.dash(13, .heavy)).foregroundStyle(Palette.state(state))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
            }
        }
    }
}

struct WeatherLine: View {
    let weather: WidgetFeed.Weather?
    let size: CGFloat

    var body: some View {
        if let w = weather {
            HStack(alignment: .firstTextBaseline, spacing: size * 0.25) {
                Image(systemName: w.symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: size * 0.95))
                Text("\(Int(w.temperature.rounded()))°")
                    .font(.dash(size))
                    .foregroundStyle(Palette.text)
                Image(systemName: "drop.fill")
                    .font(.system(size: size * 0.7))
                    .foregroundStyle(Palette.humidity(w.humidity))
                Text("\(Int(w.humidity.rounded()))%")
                    .font(.dash(size, .semibold))
                    .foregroundStyle(Palette.text)
            }
            .lineLimit(1)
            .monospacedDigit()
        }
    }
}

/// Today's high and low, and the chance of rain: in a line, or one above the other.
struct WeatherRange: View {
    let weather: WidgetFeed.Weather
    var size: CGFloat = 15
    var stacked = false

    var body: some View {
        let range = [weather.high.map { Words.t("High %@°", Int($0.rounded())) },
                     weather.low.map { Words.t("Low %@°", Int($0.rounded())) }].compactMap { $0 }
        let rain = weather.rainChance.map { Words.t("Rain %@%%", Int($0.rounded())) }
        Group {
            if stacked {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(range.joined(separator: " "))
                    if let rain { Text(rain) }
                }
            } else {
                Text((range + [rain].compactMap { $0 }).joined(separator: "  ·  "))
            }
        }
        .font(.dash(size, .semibold))
        .foregroundStyle(Palette.secondary)
        .lineLimit(1)
        .fixedSize()
    }
}

/// CPU, temperature, memory, the fullest disk and the network, in one row.
/// CPU, GPU, temperature, memory and the Mac's disk in one row, and in the widest size the network beside them.
struct StatsStrip: View {
    let system: WidgetFeed.System
    var battery: WidgetFeed.Battery? = nil  // kept for callers; the strip leaves the battery to the system page
    var big = false

    var body: some View {
        let fig: CGFloat = big ? 22 : 15
        HStack(alignment: .top, spacing: big ? 18 : 8) {
            stat("CPU", Words.percent(system.cpu), Palette.quality(system.cpu, fair: 0.6, poor: 0.85), system.cpu ?? 0, fig)
            if let gpu = system.gpu {
                stat("GPU", Words.percent(gpu), Palette.quality(gpu, fair: 0.6, poor: 0.85), gpu, fig)
            }
            if let t = system.temperature {
                stat(Words.t("TEMP"), "\(Int(t.rounded()))°", Palette.quality(t, fair: 70, poor: 90), t / 110, fig)
            }
            stat(Words.t("RAM"), Words.percent(system.memory),
                 system.pressure >= 4 ? Palette.down : system.pressure >= 2 ? Palette.waiting : Palette.up, system.memory, fig)
            if let v = system.volumes.first(where: { $0.isInternal }) ?? system.volumes.first {
                stat(Words.t("DISK"), Words.percent(v.used), Palette.quality(v.used, fair: 0.8, poor: 0.92), v.used, fig)
            }
            if big {
                VStack(alignment: .leading, spacing: 3) {
                    Caption(Words.t("NETWORK"), size: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("↓ " + Words.rate(system.download))
                        Text("↑ " + Words.rate(system.upload))
                    }
                    .font(.dash(13, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .fixedSize()
                }
            }
        }
    }

    private func stat(_ name: String, _ value: String, _ color: Color, _ level: Double, _ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Caption(name, size: big ? 10 : 9)
            Text(value).font(.dash(size)).monospacedDigit().foregroundStyle(color).lineLimit(1)
            FillBar(value: level, color: color, height: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The playing track in a line: cover, title, artist, and its progress under them.
struct TrackLine: View {
    let track: WidgetFeed.Track
    let cover: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Cover(image: cover, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(track.title).font(.dash(15)).foregroundStyle(Palette.text)
                    Text(track.artist).font(.dash(15, .medium)).foregroundStyle(Palette.secondary)
                }
                .lineLimit(1)
                TrackProgress(track: track)
            }
        }
    }
}

enum BatteryStyle {
    /// Green, amber at 20% or under, red at 10% or under, unless it is charging.
    static func color(_ b: WidgetFeed.Battery) -> Color {
        if b.charging || b.onPower { return Palette.up }
        return b.level <= 0.1 ? Palette.down : b.level <= 0.2 ? Palette.waiting : Palette.up
    }

    /// "Charging", "On power", or "3 h 20 min left".
    static func note(_ b: WidgetFeed.Battery) -> String {
        if b.charging { return Words.t("charging") }
        if b.onPower { return Words.t("on power") }
        if let m = b.minutesLeft { return Words.t("%@ left", Words.duration(Double(m) * 60)) }
        return Words.t("on battery")
    }
}

// MARK: music

struct Cover: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Palette.panel
                    Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(Palette.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous))
    }
}

/// How far into the track, drawn live by macOS while it plays.
struct TrackProgress: View {
    let track: WidgetFeed.Track
    var times = false

    var body: some View {
        if let duration = track.duration, duration > 0 {
            let start = track.started
            VStack(spacing: 4) {
                if Self.live, track.playing, start + duration > Date() {
                    ProgressView(timerInterval: start...(start + duration), countsDown: false) { EmptyView() }
                        currentValueLabel: { EmptyView() }
                        .progressViewStyle(.linear)
                        .tint(Palette.text)
                } else {
                    FillBar(value: track.position / duration, color: Palette.text, height: 4)
                }
                if times {
                    HStack {
                        if Self.live, track.playing, start + duration > Date() {
                            Text(timerInterval: start...(start + duration), countsDown: false)
                        } else {
                            Text(Self.clock(track.position))
                        }
                        Spacer()
                        Text(Self.clock(duration))
                    }
                    .font(.dash(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondary)
                }
            }
        }
    }

    /// Offscreen renders (Widget/snapshot.swift) cannot draw the live progress; they get the bar as it is now.
    #if SNAPSHOT
    static let live = false
    #else
    static let live = true
    #endif

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

struct MusicPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        if let track = feed.track {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 4) {
                    Cover(image: entry.cover, size: 74)
                    Spacer(minLength: 0)
                    Text(track.title).font(.dash(14)).foregroundStyle(Palette.text).lineLimit(1)
                    Text(track.artist).font(.dash(12, .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                    TrackProgress(track: track)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            default:
                let cover: CGFloat = family == .systemMedium ? 138 : family == .systemLarge ? 150 : 320
                let layout = family == .systemLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                layout {
                    Cover(image: entry.cover, size: cover)
                    VStack(alignment: .leading, spacing: 4) {
                        Caption(track.playing ? track.player.uppercased() : Words.t("PAUSED · %@", track.player.uppercased()))
                        Text(track.title)
                            .font(.dash(family == .systemExtraLarge ? 34 : 20))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                        Text(track.artist)
                            .font(.dash(family == .systemExtraLarge ? 24 : 15, .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(track.album)
                            .font(.dash(family == .systemExtraLarge ? 18 : 13, .medium))
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        TrackProgress(track: track, times: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            Quiet(title: Words.t("NOW PLAYING"), message: Words.t("Nothing playing"),
                  symbol: "music.note", hint: Words.t("Play something in Music or Spotify."))
        }
    }
}

/// A page with nothing to show right now.
struct Quiet: View {
    let title: String
    let message: String
    let symbol: String
    /// What to do about it, in a line (EmptyStates.swift), and where in deskdash Widgets.app a click goes.
    var hint: String? = nil
    var link: AppRoute? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caption(title)
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Palette.faint)
            Text(message).font(.dash(15)).foregroundStyle(Palette.secondary)
            if let hint { EmptyHint(hint) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(link?.url)
    }
}

// MARK: agents

/// The sessions that want attention first: needs you, working, done; idle ones only counted.
struct AgentsPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily


    var body: some View {
        let active = feed.sessions.filter { $0.state != "idle" }
            .sorted(by: WidgetFeed.Session.comesFirst)
        let idle = feed.sessions.count - active.count
        if active.isEmpty && feed.activityComplete == false {
            Quiet(title: Words.t("AGENTS"), message: Words.t("Activity unavailable"), symbol: "questionmark.circle")
        } else if active.isEmpty {
            Quiet(title: Words.t("AGENTS"),
                  message: idle > 0 ? Words.t("%@ idle", idle) : Words.t("No sessions"),
                  symbol: "moon.zzz", hint: Words.t("Claude Code and Codex sessions show here as they run."))
        } else if family.isSmall {
            small(active, idle: idle)
        } else {
            // The ones that want attention first, then, where there is room, the idle ones, newest first and dimmed.
            // Rows that fit the height at this size; the extra large size has two columns of them rather than bigger type.
            let perColumn = family == .systemMedium ? 3 : 6
            let columns = family == .systemExtraLarge ? 2 : 1
            let idleOnes = WidgetPages.read().showIdle == false ? []
                : feed.sessions.filter { $0.state == "idle" }.sorted { $0.since > $1.since }
            let shown = Array((active + idleOnes).prefix(perColumn * columns))
            let rows = (shown.count + columns - 1) / columns
            let hidden = feed.sessions.count - shown.count
            let roomy = family != .systemMedium && rows <= 4 && (rows < 4 || hidden == 0)
            VStack(alignment: .leading, spacing: 8) {
                if roomy {
                    Caption(Words.t("AGENTS"))
                    if feed.activityComplete == false {
                        Caption(Words.t("Partial activity"))
                    } else {
                        AgentsLine(sessions: active)
                    }
                    Divider().overlay(Palette.faint)
                }
                HStack(alignment: .top, spacing: 24) {
                    ForEach(0..<columns, id: \.self) { c in
                        VStack(alignment: .leading, spacing: family == .systemMedium ? 8 : 10) {
                            ForEach(Array(shown.dropFirst(c * rows).prefix(rows).enumerated()), id: \.offset) { _, s in
                                SessionRow(session: s, now: entry.date, big: roomy)
                                    .padding(.horizontal, roomy ? 10 : 0)
                                    .padding(.vertical, roomy ? 5 : 0)
                                    .background(Palette.panel.opacity(roomy ? 1 : 0), in: RoundedRectangle(cornerRadius: 12))
                                    .opacity(s.state == "idle" ? 0.55 : 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                Spacer(minLength: 0)
                if hidden > 0 {
                    let hiddenIdle = idleOnes.count - shown.filter { $0.state == "idle" }.count
                    Text(hiddenIdle == hidden ? Words.t("%@ more idle", hidden)
                         : Words.t("%@ more, %@ of them idle", hidden, hiddenIdle))
                        .font(.dash(11, .medium))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func small(_ active: [WidgetFeed.Session], idle: Int) -> some View {
        let top = active[0]
        let same = active.filter { $0.state == top.state }.count
        return VStack(alignment: .leading, spacing: 3) {
            Caption(feed.activityComplete == false ? Words.t("Partial activity") : Words.t("AGENTS"))
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(same)").font(.dash(44)).foregroundStyle(Palette.state(top.state))
                Text(Words.state(top.state)).font(.dash(13, .heavy)).foregroundStyle(Palette.state(top.state))
            }
            Text(top.name).font(.dash(13)).foregroundStyle(Palette.text).lineLimit(2)
            let others = active.count - same
            if others > 0 {
                Text(Words.t("+%@ more", others))
                    .font(.dash(11, .medium)).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SessionRow: View {
    let session: WidgetFeed.Session
    let now: Date
    var big = false

    var body: some View {
        let color = Palette.state(session.state)
        HStack(spacing: 8) {
            Image(systemName: session.state == "waiting" ? "hand.raised.fill" : session.state == "done" ? "checkmark" :
                    session.state == "working" ? "waveform" : "pause.fill")
                .font(.system(size: big ? 16 : 12, weight: .bold)).foregroundStyle(color)
                .frame(width: big ? 32 : 25, height: big ? 32 : 25)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: big ? 10 : 8))
                .widgetAccentable()
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name)
                    .font(.dash(big ? 17 : 14)).minimumScaleFactor(0.85)
                    .foregroundStyle(Palette.text)
                HStack(spacing: 5) {
                    Text(Words.state(session.state)).font(.dash(big ? 13 : 11, .heavy)).foregroundStyle(color)
                    Text(([Words.duration(now.timeIntervalSince(session.since))] + [session.detail, session.project]
                        .compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: " · "))
                        .font(.dash(big ? 13 : 11, .medium))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Caption(session.kind.uppercased(), color: Palette.secondary, size: 9)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: tokens

struct TokensPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        if let t = feed.currentTokens(at: entry.date) {
            VStack(alignment: .leading, spacing: 10) {
                switch family {
                case .systemSmall:
                    VStack(alignment: .leading, spacing: 2) {
                        Caption(Words.t("TODAY"))
                        Figure(value: t.today > 0 ? Words.tokens(t.today) : "—", size: 42)
                        if let cost = t.cost { CostLine(tokens: t, cost: cost, size: 12, compact: true) }
                        Spacer(minLength: 0)
                        summary(Words.t("7 DAYS"), Words.tokens(t.week), 13)
                        summary(Words.t("STREAK"), Words.t("%lld days", t.streak), 13)
                    }
                default:
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Caption(Words.t("TODAY"))
                            Figure(value: t.today > 0 ? Words.tokens(t.today) : "—", size: family == .systemExtraLarge ? 76 : 54)
                            if !family.isTall { AgentTokens(tokens: t) }
                            if let cost = t.cost { CostLine(tokens: t, cost: cost).padding(.top, 4) }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 3) {
                            summary(Words.t("7 DAYS"), Words.tokens(t.week), 15)
                            summary(Words.t("30 DAYS"), Words.tokens(t.month), 15)
                            summary(Words.t("ALL TIME"), Words.tokens(t.allTime), 15)
                            summary(Words.t("STREAK"), Words.t("%lld days", t.streak), 15)
                        }
                        .fixedSize()
                    }
                    if family.isTall {
                        AgentTokens(tokens: t)
                        Heatmap(tokens: t, weeks: family == .systemExtraLarge ? 20 : 15)
                    }
                    if family == .systemMedium {
                        Spacer(minLength: 0)
                        WeekBars(days: Array(t.days.suffix(14)))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if feed.usageChecked == true || feed.tokens != nil {
            Quiet(title: Words.t("TOKENS"), message: Words.t("Usage unavailable"), symbol: "chart.bar")
        } else {
            Quiet(title: Words.t("TOKENS"), message: Words.t("Counting…"),
                  symbol: "chart.bar", hint: Words.t("The first count takes about half a minute."))
        }
    }

    private func summary(_ name: String, _ value: String, _ size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Caption(name, size: size * 0.65)
            Text(value).font(.dash(size)).foregroundStyle(Palette.text).monospacedDigit()
        }
        .lineLimit(1)
    }
}

/// The last two weeks as bars, today the last and brightest.
struct WeekBars: View {
    let days: [Int]

    var body: some View {
        let top = Double(max(days.max() ?? 1, 1))
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                RoundedRectangle(cornerRadius: 2)
                    .fill(i == days.count - 1 ? Palette.up : Palette.up.opacity(0.45))
                    .frame(height: max(2, 30 * Double(d) / top))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 30, alignment: .bottom)
    }
}

/// Weeks as columns, days as rows, darker to brighter green by the day's tokens, today outlined.
struct Heatmap: View {
    let tokens: WidgetFeed.Tokens
    let weeks: Int

    var body: some View {
        let days = tokens.days
        let last = days.count - 1
        let todayRow = ((tokens.todayWeekday - tokens.weekStart) % 7 + 7) % 7
        let sorted = days.filter { $0 > 0 }.sorted()
        let high = Double(sorted.isEmpty ? 1 : sorted[min(sorted.count - 1, sorted.count * 9 / 10)])
        GeometryReader { geo in
            let gap: CGFloat = 3
            let cell = min((geo.size.width - gap * CGFloat(weeks - 1)) / CGFloat(weeks), (geo.size.height - gap * 6) / 7)
            HStack(spacing: gap) {
                ForEach(0..<weeks, id: \.self) { c in
                    VStack(spacing: gap) {
                        ForEach(0..<7, id: \.self) { r in
                            let index = last - ((weeks - 1 - c) * 7 + (todayRow - r))
                            let value = index >= 0 && index <= last ? days[index] : nil
                            RoundedRectangle(cornerRadius: cell * 0.2)
                                .fill(color(value, high))
                                .overlay {
                                    if index == last {
                                        RoundedRectangle(cornerRadius: cell * 0.2).stroke(Palette.text, lineWidth: 1)
                                    }
                                }
                                .frame(width: cell, height: cell)
                                .opacity(value == nil ? 0 : 1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func color(_ value: Int?, _ high: Double) -> Color {
        guard let value, value > 0 else { return Palette.panel }
        let level = min(1, Double(value) / max(high, 1))
        return Palette.up.opacity(0.25 + 0.75 * level)
    }
}

// MARK: system

struct SystemPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        if let s = feed.system {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) { cpu(s, 26); temp(s, 26) }
                    HStack(alignment: .top) { memory(s, 26); diskOrBattery(s, 26) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .systemMedium:
                VStack(alignment: .leading, spacing: 10) {
                    // Five figures, the ones the Other Macs page shows for a Mac. The battery is in the line under
                    // the chart, so it has a place here only on a Mac that reports no GPU.
                    HStack(alignment: .top, spacing: 10) {
                        cpu(s, 26)
                        if let g = s.gpu { gpu(g, 26) }
                        temp(s, 26); memory(s, 26); disk(s, 26)
                        if s.gpu == nil, let b = feed.battery { battery(b, 26) }
                    }
                    AreaChart(values: s.cpuHistory, maximum: 1, color: Palette.quality(s.cpu, fair: 0.6, poor: 0.85))
                    footer(s)
                }
            default:
                let cpuPanel = panel { cpu(s, 26) } chart: {
                    AreaChart(values: s.cpuHistory, maximum: 1, color: Palette.quality(s.cpu, fair: 0.6, poor: 0.85))
                }
                let tempPanel = panel { temp(s, 26) } chart: {
                    AreaChart(values: s.temperatureHistory, maximum: 110, color: Palette.quality(s.temperature, fair: 70, poor: 90))
                }
                let memoryPanel = panel { memory(s, 26) } chart: {
                    AreaChart(values: s.memoryHistory, maximum: 1, color: memoryColor(s))
                }
                let diskPanel = panel { disk(s, 26) } chart: { volumes(s) }
                VStack(spacing: 8) {
                    if family == .systemExtraLarge {
                        HStack(spacing: 8) { cpuPanel; tempPanel; memoryPanel; diskPanel }
                    } else {
                        HStack(spacing: 8) { cpuPanel; tempPanel }.frame(maxHeight: .infinity)
                        HStack(spacing: 8) { memoryPanel; diskPanel }.frame(maxHeight: .infinity)
                    }
                    footer(s)
                }
            }
        } else {
            Quiet(title: Words.t("SYSTEM"), message: Words.t("No readings yet"), symbol: "cpu",
                  hint: Words.t("The first readings come within seconds."))
        }
    }

    private func memoryColor(_ s: WidgetFeed.System) -> Color {
        s.pressure >= 4 ? Palette.down : s.pressure >= 2 ? Palette.waiting : Palette.up
    }

    private func block(_ name: String, _ value: String, _ unit: String, _ color: Color, _ level: Double?, _ size: CGFloat)
        -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Caption(name, size: 10).minimumScaleFactor(0.7)  // five in a row: "STORAGE" is a little wider than its place
            Figure(value: value, unit: unit, size: size, color: color)
            if let level { FillBar(value: level, color: color, height: 4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cpu(_ s: WidgetFeed.System, _ size: CGFloat) -> some View {
        let c = Palette.quality(s.cpu, fair: 0.6, poor: 0.85)
        return block("CPU", s.cpu.map { "\(Int(($0 * 100).rounded()))" } ?? "–", "%", c, s.cpu, size)
    }

    private func gpu(_ gpu: Double, _ size: CGFloat) -> some View {
        block("GPU", "\(Int((gpu * 100).rounded()))", "%", Palette.quality(gpu, fair: 0.6, poor: 0.85), gpu, size)
    }

    private func temp(_ s: WidgetFeed.System, _ size: CGFloat) -> some View {
        let c = Palette.quality(s.temperature, fair: 70, poor: 90)
        return block(Words.t("TEMP"), s.temperature.map { "\(Int($0.rounded()))°" } ?? "–", "", c,
                     s.temperature.map { $0 / 110 }, size)
    }

    private func memory(_ s: WidgetFeed.System, _ size: CGFloat) -> some View {
        block(Words.t("MEMORY"), "\(Int((s.memory * 100).rounded()))", "%", memoryColor(s), s.memory, size)
    }

    private func disk(_ s: WidgetFeed.System, _ size: CGFloat) -> some View {
        let v = s.volumes.first { $0.isInternal } ?? s.volumes.first
        let used = v?.used
        return block(Words.t("STORAGE"), used.map { "\(Int(($0 * 100).rounded()))" } ?? "–", "%",
                     Palette.quality(used, fair: 0.8, poor: 0.92), used, size)
    }

    /// A laptop's battery in the disk's place, where there is room for only one of them.
    @ViewBuilder
    private func diskOrBattery(_ s: WidgetFeed.System, _ size: CGFloat) -> some View {
        if let b = feed.battery { battery(b, size) } else { disk(s, size) }
    }

    private func battery(_ b: WidgetFeed.Battery, _ size: CGFloat) -> some View {
        block(Words.t("BATTERY"), "\(Int((b.level * 100).rounded()))", b.charging ? "%⚡" : "%",
              BatteryStyle.color(b), b.level, size)
    }

    private func panel<Head: View, Chart: View>(@ViewBuilder _ head: () -> Head, @ViewBuilder chart: () -> Chart) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            head()
            chart().frame(maxHeight: .infinity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Each disk: this Mac's own (all its volumes, which share its space) and each attached one, with what is used
    /// of how much, and under them how fast the disks read and write.
    private func volumes(_ s: WidgetFeed.System) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(s.volumes.prefix(3).enumerated()), id: \.offset) { _, v in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(v.isInternal ? Words.t("This Mac") : v.name)
                            .font(.dash(12)).foregroundStyle(Palette.text)
                        Spacer(minLength: 4)
                        Text(Words.t("%@ free", Words.bytes(v.free)))
                            .font(.dash(11, .medium)).foregroundStyle(Palette.secondary)
                    }
                    FillBar(value: v.used, color: Palette.quality(v.used, fair: 0.8, poor: 0.92), height: 4)
                    // The panel is narrow at every size: the space used, not the volumes' names.
                    Text(Words.t("used %@ / %@", Words.bytes(v.total - v.free), Words.bytes(v.total)))
                        .font(.dash(10, .medium)).foregroundStyle(Palette.secondary)
                        .minimumScaleFactor(0.7)
                }
                .lineLimit(1)
            }
            if family.isTall, let reads = s.diskReadHistory, let writes = s.diskWriteHistory, reads.count > 1 {
                let top = max(1e6, (reads + writes).compactMap { $0 }.max() ?? 0)
                ZStack {
                    AreaChart(values: reads, maximum: top, color: Palette.working)
                    AreaChart(values: writes, maximum: top, color: Palette.waiting)
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            if s.diskRead != nil || s.diskWrite != nil {
                // Fit: with minimumScaleFactor the first of two Texts was cut short ("Read 18.0 MB…") in the large size.
                Fit(11, down: 0.6) { size in
                    HStack(spacing: 10) {
                        Text(Words.t("Read %@", Words.rate(s.diskRead))).foregroundStyle(Palette.working)
                        Text(Words.t("Write %@", Words.rate(s.diskWrite))).foregroundStyle(Palette.waiting)
                    }
                    .font(.dash(size, .semibold))
                    .lineLimit(1)
                }
            }
        }
    }

    /// The battery, the load and the network; in the tall sizes the busiest processes on a line of their own.
    private func footer(_ s: WidgetFeed.System) -> some View {
        let power = feed.battery.map { [Words.t("battery %@ %@", Words.percent($0.level), BatteryStyle.note($0))] } ?? []
        let first = power + [Words.t("load %@", String(format: "%.1f", s.load)),
                             "↓ " + Words.rate(s.download), "↑ " + Words.rate(s.upload)]
        let top = s.top.prefix(3).map { "\($0.name) \(Int(($0.cpu * 100).rounded()))%" }
        return VStack(alignment: .leading, spacing: 2) {
            Text(first.joined(separator: " · "))
            if family.isTall, !top.isEmpty {
                Text(Words.t("Busiest: %@", top.joined(separator: " · ")))
            }
        }
        .font(.dash(11, .medium))
        .foregroundStyle(Palette.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: markets

struct MarketsPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    private var markets: [WidgetFeed.Market] { entry.markets ?? feed.markets }

    var body: some View {
        if markets.isEmpty {
            Quiet(title: Words.t("MARKETS"), message: Words.t("No prices yet"), symbol: "chart.line.uptrend.xyaxis",
                  hint: entry.quoteNote ?? Words.t("Click to choose symbols in DeskDash."),
                  link: .settings(tab: "markets"))
        } else if family.isSmall {
            let m = markets[0]
            let color = m.change >= 0 ? Palette.up : Palette.down
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(m.symbol).font(.dash(15, .heavy)).foregroundStyle(Palette.text)
                    Spacer(minLength: 4)
                    if let currency = m.currency { Caption(currency, size: 9) }
                }
                if let name = m.name { Text(name).font(.dash(11, .medium)).foregroundStyle(Palette.secondary).lineLimit(1) }
                Sparkline(values: m.spark, color: color).frame(maxHeight: .infinity).padding(.vertical, 4)
                Figure(value: Words.price(m.price), size: 26)
                Text(String(format: "%+.2f%%", m.change * 100)).font(.dash(14)).foregroundStyle(color)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let rows = family == .systemMedium ? 3 : 6
            VStack(spacing: 0) {
                ForEach(Array(markets.prefix(rows).enumerated()), id: \.offset) { i, m in
                    if i > 0 { Rectangle().fill(Palette.faint).frame(height: 1) }
                    row(m).frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func row(_ m: WidgetFeed.Market) -> some View {
        let color = m.change >= 0 ? Palette.up : Palette.down
        let big: CGFloat = family == .systemExtraLarge ? 28 : 19
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(m.symbol).font(.dash(big * 0.75, .heavy)).foregroundStyle(Palette.text)
                if let name = m.name {
                    Text(name).font(.dash(big * 0.5, .medium)).foregroundStyle(Palette.secondary)
                }
            }
            .frame(width: big * 4.2, alignment: .leading)
            Sparkline(values: m.spark, color: color).frame(maxHeight: big * 1.2)
            Text(Words.price(m.price)).font(.dash(big)).monospacedDigit().foregroundStyle(Palette.text)
            Text(String(format: "%+.2f%%", m.change * 100))
                .font(.dash(big * 0.65))
                .monospacedDigit()
                .foregroundStyle(color)
                .frame(width: big * 3.4, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

// MARK: photos

/// The photo fills the widget behind this (see `PageBackground`); this draws only when it was taken.
struct PhotoPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        if entry.photo == nil {
            Quiet(title: Words.t("PHOTOS"), message: Words.t("No photos"), symbol: "photo",
                  hint: Words.t("Click to choose an album or a folder."),
                  link: .settings(tab: "photos"))
        } else {
            VStack {
                Spacer()
                if let taken = feed.photo?.taken {
                    Text(taken, format: .dateTime.year().month(.abbreviated).day())
                        .environment(\.locale, feed.locale)
                        .font(.dash(family.isSmall ? 11 : 13, .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.8), radius: 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Black, or the photo for the photos page.
struct PageBackground: View {
    let entry: FeedEntry
    let page: String

    var body: some View {
        if page == "photos", let photo = entry.photo {
            ZStack {
                Image(nsImage: photo).resizable().scaledToFill()
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
            }
        } else {
            Palette.backdrop
        }
    }
}
