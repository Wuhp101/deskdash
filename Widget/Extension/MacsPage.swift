import SwiftUI
import WidgetKit

// The Macs page: the other Macs that share `share.folder` with this one (Sources/deskdash/RemoteStatus.swift), a row
// per Mac: online or when it was last heard from, CPU, GPU, temperature, memory, storage, the agents that need you and
// that work, and today's tokens. Laid out per size for one Mac, two, and three or more; an offline Mac's last figures
// are dimmed. In the rotating widget it shows only while there is another Mac (the feeder adds "macs" to the pages).

struct MacsPage: View {
    let entry: FeedEntry
    let feed: WidgetFeed
    let family: WidgetFamily

    var body: some View {
        let macs = RemoteFolder.shown(feed.remotes ?? [], at: entry.date)
        let now = entry.date
        if macs.isEmpty {
            Quiet(title: Words.t("OTHER MACS"), message: Words.t("No other Macs"),
                  symbol: "desktopcomputer")
        } else {
            switch family {
            case .systemSmall:
                if macs.count == 1 {
                    MacSmall(mac: macs[0], now: now).widgetURL(DeviceLink(macs[0].id).url)
                } else {
                    rows(macs, max: 4, spacing: macs.count == 2 ? 10 : 6) {
                        MacLine(mac: $0, now: now, style: macs.count == 2 ? .smallTwo : .small)
                    }
                }
            case .systemMedium:
                if macs.count == 1 {
                    MacCard(mac: macs[0], now: now).widgetURL(DeviceLink(macs[0].id).url)
                } else if macs.count == 2 {
                    rows(macs, max: 2, spacing: 12) { MacBlock(mac: $0, now: now) }
                } else {
                    rows(macs, max: 4, spacing: 5) { MacLine(mac: $0, now: now, style: .medium) }
                }
            case .systemLarge:
                if macs.count == 1 {
                    MacCard(mac: macs[0], now: now, big: true, chart: true).widgetURL(DeviceLink(macs[0].id).url)
                } else if macs.count == 2 {
                    VStack(spacing: 8) {
                        ForEach(macs, id: \.id) { mac in device(mac) { MacCard(mac: mac, now: now, chart: true).macPanel() } }
                    }
                } else if macs.count <= 4 {
                    rows(macs, max: 4, spacing: 14) { MacBlock(mac: $0, now: now) }
                } else {
                    rows(macs, max: 7, spacing: 9) { MacLine(mac: $0, now: now, style: .medium) }
                }
            default:
                if macs.count == 1 {
                    MacCard(mac: macs[0], now: now, big: true, chart: true, wide: true).widgetURL(DeviceLink(macs[0].id).url)
                } else if macs.count == 2 {
                    HStack(spacing: 8) {
                        ForEach(macs, id: \.id) { mac in device(mac) { MacCard(mac: mac, now: now, chart: true).macPanel() } }
                    }
                } else if macs.count <= 4 {
                    let pairs = stride(from: 0, to: macs.count, by: 2).map { Array(macs[$0..<min($0 + 2, macs.count)]) }
                    VStack(spacing: 8) {
                        ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                            HStack(spacing: 8) {
                                ForEach(pair, id: \.id) { mac in device(mac) { MacCard(mac: mac, now: now).macPanel() } }
                                if pair.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                            }
                        }
                    }
                } else {
                    // Two columns of lines.
                    let half = (min(macs.count, 14) + 1) / 2
                    HStack(alignment: .top, spacing: 24) {
                        rows(Array(macs.prefix(half)), max: 7, spacing: 9, more: false) { MacLine(mac: $0, now: now, style: .medium) }
                        rows(Array(macs.dropFirst(half)), max: 7, spacing: 9) { MacLine(mac: $0, now: now, style: .medium) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func device<V: View>(_ mac: RemoteStatus, @ViewBuilder content: () -> V) -> some View {
        Link(destination: DeviceLink(mac.id).url) { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }

    /// Up to `max` Macs one under another, and how many more there are.
    private func rows<Row: View>(_ macs: [RemoteStatus], max: Int, spacing: CGFloat, more: Bool = true,
                                 @ViewBuilder row: @escaping (RemoteStatus) -> Row) -> some View {
        let shown = macs.count > max ? Array(macs.prefix(max - 1)) : macs
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(shown, id: \.id) { mac in device(mac) { row(mac) } }
            if more, macs.count > shown.count {
                Text(Words.t("[macs] +%@ more", macs.count - shown.count))
                    .font(.dash(11, .medium))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: what each size draws

/// One Mac in a whole small widget: its name, four figures, and its agents or when it was last heard from.
struct MacSmall: View {
    let mac: RemoteStatus
    let now: Date

    var body: some View {
        let offline = mac.offline(at: now)
        VStack(alignment: .leading, spacing: 6) {
            MacName(mac: mac, now: now, size: 14)
            if let s = mac.system {
                let figures = MacFigures.of(s)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) { cell(figures.cpu); cell(figures.temperature ?? figures.gpu ?? figures.disk) }
                    HStack(alignment: .top, spacing: 8) { cell(figures.memory); cell(figures.disk) }
                }
                .opacity(offline ? 0.4 : 1)
            }
            Spacer(minLength: 0)
            MacAgents(mac: mac, now: now, size: 11, tokens: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func cell(_ f: MacFigures.Item?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let f {
                Caption(f.caption, size: 9)
                Text(f.value).font(.dash(20)).monospacedDigit().foregroundStyle(f.color).lineLimit(1).minimumScaleFactor(0.6)
                FillBar(value: f.level, color: f.color, height: 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One Mac with room to spare: its name and state, the figures with their bars, (where tall) its CPU over the last
/// 10 minutes, and its agents and tokens.
struct MacCard: View {
    let mac: RemoteStatus
    let now: Date
    var big = false
    var chart = false
    /// The strip's larger figures and the network beside them: only the extra large size has the width.
    var wide = false

    var body: some View {
        let offline = mac.offline(at: now)
        VStack(alignment: .leading, spacing: big ? 12 : 8) {
            MacName(mac: mac, now: now, size: big ? 18 : 15, state: true)
            let history = chart && mac.system?.cpuHistory.contains { $0 != nil } == true
            if let s = mac.system {
                StatsStrip(system: s, big: wide).opacity(offline ? 0.4 : 1)
                if history {
                    let color = ReportSignal.load(s.cpu).tint
                    VStack(alignment: .leading, spacing: 3) {
                        Caption(Words.t("CPU, 10 MIN"), size: 9)
                        AreaChart(values: s.cpuHistory, maximum: 1, color: offline ? Palette.idle : color)
                    }
                    .frame(maxHeight: .infinity)
                    .opacity(offline ? 0.5 : 1)
                }
            } else {
                Text(Words.t("No readings")).font(.dash(13, .medium)).foregroundStyle(Palette.secondary)
            }
            if !history { Spacer(minLength: 0) }
            MacAgents(mac: mac, now: now, size: big ? 13 : 11, tokens: true, seen: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One Mac in a few lines: its name with its agents and tokens, then the figures with their bars.
struct MacBlock: View {
    let mac: RemoteStatus
    let now: Date

    var body: some View {
        let offline = mac.offline(at: now)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                MacName(mac: mac, now: now, size: 14)
                Spacer(minLength: 4)
                if offline {
                    LastSeen(mac: mac, now: now, size: 11)
                } else {
                    MacAgents(mac: mac, now: now, size: 11, tokens: true, compact: true)
                }
            }
            if let s = mac.system {
                StatsStrip(system: s).opacity(offline ? 0.4 : 1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One Mac in one or two lines, for lists of them.
struct MacLine: View {
    enum Style { case small, smallTwo, medium }
    let mac: RemoteStatus
    let now: Date
    let style: Style

    var body: some View {
        let offline = mac.offline(at: now)
        let figures = mac.system.map(MacFigures.of)
        VStack(alignment: .leading, spacing: style == .smallTwo ? 3 : 2) {
            HStack(spacing: 6) {
                MacName(mac: mac, now: now, size: style == .medium ? 13 : 12)
                Spacer(minLength: 2)
                switch style {
                case .small:
                    if let cpu = figures?.cpu, !offline {
                        Text(cpu.value).font(.dash(12)).monospacedDigit().foregroundStyle(cpu.color)
                    }
                case .smallTwo:
                    EmptyView()
                case .medium:
                    if !offline { MacAgents(mac: mac, now: now, size: 11, tokens: true, compact: true) }
                }
            }
            if offline {
                LastSeen(mac: mac, now: now, size: 10)
            } else {
                switch style {
                case .small:
                    MacAgents(mac: mac, now: now, size: 10, tokens: false, compact: true)
                case .smallTwo:
                    if let figures {
                        HStack(spacing: 7) { pair(figures.cpu); pair(figures.temperature ?? figures.memory) }
                        HStack(spacing: 7) { pair(figures.memory); pair(figures.disk) }
                    }
                    MacAgents(mac: mac, now: now, size: 10, tokens: false, compact: true)
                case .medium:
                    if let figures {
                        HStack(spacing: 9) {
                            pair(figures.cpu)
                            if let gpu = figures.gpu { pair(gpu) }
                            if let t = figures.temperature { pair(t) }
                            pair(figures.memory)
                            pair(figures.disk)
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pair(_ f: MacFigures.Item?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let f {
                Text(f.caption).font(.dash(8, .heavy)).foregroundStyle(Palette.secondary)
                Text(f.value).font(.dash(style == .medium ? 12 : 11)).monospacedDigit().foregroundStyle(f.color)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: parts

/// The Mac's name after a dot that is green while it is online; `state` adds "online", or when it was last heard from.
struct MacName: View {
    let mac: RemoteStatus
    let now: Date
    var size: CGFloat
    var state = false

    /// This widget's own build, stamped into its bundle by the build scripts; nil in an unstamped build (snapshots).
    nonisolated(unsafe) static var own: RemoteStatus.Build? = .current

    static func behind(_ mac: RemoteStatus) -> Bool {
        guard let own else { return false }
        return mac.build.map { $0.behind(own) } ?? true
    }

    var body: some View {
        let offline = mac.offline(at: now)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ReportMark(mac, at: now).icon(max(12, size * 0.94))
                .foregroundStyle(offline ? Palette.idle : Palette.up)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.05 }
                .widgetAccentable()
            Text(mac.name)
                .font(.dash(size))
                .foregroundStyle(offline ? Palette.secondary : Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .truncationMode(.middle)  // "MacBook Pro (M1)" and "MacBook Pro (M5)" differ at the end
                .layoutPriority(1)
            if state {
                Spacer(minLength: 4)
                if offline {
                    LastSeen(mac: mac, now: now, size: size * 0.7)
                } else {
                    HStack(spacing: 6) {
                        // On an older deskdash than this Mac's (or one from before builds were reported): update it
                        // there, with scripts/update-widget.sh.
                        if Self.behind(mac) {
                            Text(Words.t("OLDER BUILD")).font(.dash(size * 0.62, .heavy)).foregroundStyle(Palette.waiting)
                        }
                        if let b = mac.battery, !b.onPower {
                            Text("\(Int((b.level * 100).rounded()))%")
                                .font(.dash(size * 0.7, .semibold)).foregroundStyle(BatteryStyle.color(b))
                        }
                        Text(now.timeIntervalSince(mac.written) < 60 ? Words.t("just now") : Words.ago(now.timeIntervalSince(mac.written))).font(.dash(size * 0.62, .heavy)).foregroundStyle(Palette.up)
                    }
                    .fixedSize()
                }
            }
        }
    }
}

/// "Delayed · 7m ago": in amber for the first hour (something may be wrong), then grey (a Mac shut for the night).
struct LastSeen: View {
    let mac: RemoteStatus
    let now: Date
    var size: CGFloat

    static let quietAfter: TimeInterval = 3600

    var body: some View {
        let age = now.timeIntervalSince(mac.written)
        Text(mac.reportDelayed(at: now) ? Words.t("Delayed · %@", Words.ago(age)) : Words.t("Last report %@", Words.ago(age)))
            .font(.dash(size, .semibold))
            .foregroundStyle(age > Self.quietAfter ? Palette.secondary : Palette.waiting)
            .lineLimit(1)
            .fixedSize()
    }
}

/// The Mac's agents that need you and that work, and today's tokens; a quiet line when no agent does anything.
struct MacAgents: View {
    let mac: RemoteStatus
    let now: Date
    var size: CGFloat
    var tokens = true
    /// Colored counts only ("● 1  ● 2"), for a line beside the name.
    var compact = false
    /// An offline Mac's "Delayed · 7m ago" in the agents' place; false where its name already says so.
    var seen = true

    var body: some View {
        let a = mac.reportedActivity ?? .init()
        HStack(spacing: compact ? 7 : 10) {
            if mac.offline(at: now) {
                // Its last counts are not news: when it was heard from, where nothing else says so.
                if seen, !compact { LastSeen(mac: mac, now: now, size: size) }
            } else if mac.reportedActivity == nil {
                if !compact { Text(Words.t("Activity unavailable")).foregroundStyle(Palette.secondary) }
            } else if a.waiting == 0 && a.working == 0 {
                if !compact {
                    Text(Words.t("No agent working")).foregroundStyle(Palette.secondary)
                }
            } else {
                if a.waiting > 0 { count(a.waiting, Palette.waiting, Words.t("need you")) }
                if a.working > 0 { count(a.working, Palette.working, Words.t("working")) }
            }
            if !compact { Spacer(minLength: 0) }
            if tokens, let t = mac.currentTokens(at: now), t.today > 0 {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if !compact { Text(Words.t("[macs] TODAY")).font(.dash(size * 0.75, .heavy)).foregroundStyle(Palette.secondary) }
                    Text(Words.tokens(t.today)).foregroundStyle(compact ? Palette.secondary : Palette.text)
                }
            }
        }
        .font(.dash(size, .semibold))
        .lineLimit(1)
        .fixedSize(horizontal: compact, vertical: false)
    }

    private func count(_ n: Int, _ color: Color, _ word: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Circle().fill(color).frame(width: size * 0.55, height: size * 0.55)
            Text("\(n)").foregroundStyle(color).monospacedDigit()
            if !compact { Text(word).foregroundStyle(color) }
        }
    }
}

/// A Mac's figures, each with its caption, color and bar level, colored as the system page colors them.
struct MacFigures {
    struct Item {
        let caption: String
        let value: String
        let color: Color
        let level: Double
    }

    var cpu: Item
    var gpu: Item?
    var temperature: Item?
    var memory: Item
    var disk: Item?

    static func of(_ s: WidgetFeed.System) -> MacFigures {
        let volume = s.volumes.first { $0.isInternal } ?? s.volumes.first
        let memoryColor = s.memorySignal.tint
        return MacFigures(
            cpu: Item(caption: "CPU", value: Words.percent(s.cpu), color: ReportSignal.load(s.cpu).tint,
                      level: s.cpu ?? 0),
            gpu: s.gpu.map { Item(caption: "GPU", value: Words.percent($0), color: Palette.quality($0, fair: 0.6, poor: 0.85), level: $0) },
            temperature: s.temperature.map {
                Item(caption: Words.t("TEMP"), value: "\(Int($0.rounded()))°", color: Palette.quality($0, fair: 70, poor: 90),
                     level: $0 / 110)
            },
            memory: Item(caption: Words.t("RAM"), value: Words.percent(s.reportedMemory), color: memoryColor, level: s.memory),
            disk: volume.map {
                Item(caption: Words.t("DISK"), value: Words.percent($0.used), color: Palette.quality($0.used, fair: 0.8, poor: 0.92),
                     level: $0.used)
            })
    }
}

extension View {
    /// A Mac's own panel, where several share a widget.
    func macPanel() -> some View {
        padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Other Macs whose agents need you, for this Mac's clock page: "▍Studio Mac  1 need you", one line, the Mac with the
/// most first. Offline Macs are left out: what they last said is not news.
struct RemoteWaiting: View {
    let feed: WidgetFeed
    let now: Date
    var size: CGFloat = 15

    static func macs(_ feed: WidgetFeed, at now: Date) -> [RemoteStatus] {
        (feed.remotes ?? []).filter { !$0.offline(at: now) && ($0.reportedActivity?.waiting ?? 0) > 0 }
            .sorted { ($0.reportedActivity?.waiting ?? 0, $1.name) > ($1.reportedActivity?.waiting ?? 0, $0.name) }
    }

    var body: some View {
        let macs = Self.macs(feed, at: now)
        if !macs.isEmpty {
            HStack(spacing: 14) {
                ForEach(macs.prefix(2)) { mac in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.waiting).frame(width: 4, height: size + 2)
                            .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
                        Text(mac.name).font(.dash(size, .semibold)).foregroundStyle(Palette.text)
                        Text("\(mac.reportedActivity?.waiting ?? 0)").font(.dash(size)).foregroundStyle(Palette.text)
                        Text(Words.t("need you")).font(.dash(size * 0.8, .heavy)).foregroundStyle(Palette.waiting)
                    }
                    .lineLimit(1)
                }
                if macs.count > 2 { Text("+\(macs.count - 2)").font(.dash(size, .semibold)).foregroundStyle(Palette.waiting) }
            }
            .minimumScaleFactor(0.6)
        }
    }
}
