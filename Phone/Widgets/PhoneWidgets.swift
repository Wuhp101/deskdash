import SwiftUI
import WidgetKit

// The iPhone's deskdash widgets (docs/iphone.md): the Macs on the Home Screen, in StandBy and on the Lock Screen. Each
// timeline reads the shared folder itself where iOS lets it (the bookmark the app made), else what the app last read
// (snapshot.json in the app group), and asks again in 15 minutes; the app also redraws them while it shows.

struct MacsEntry: TimelineEntry {
    let date: Date
    /// The moment the Macs are judged at: the last read, not the redraw (`RemoteStatus.widgetMoment`).
    let judged: Date
    let content: PhoneWidgetContent?

    init(date: Date, snapshot: PhoneSnapshot?, family: WidgetFamily) {
        self.date = date
        let surface: PhoneWidgetContent.Surface = switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        case .systemLarge: .large
        default: .accessory
        }
        let judged = snapshot.map { RemoteStatus.widgetMoment(read: $0.written, at: date) } ?? date
        self.judged = judged
        content = snapshot.map { PhoneWidgetContent(visible: $0.shown(at: judged), at: judged, surface: surface) }
    }
}

struct MacsProvider: TimelineProvider {
    func placeholder(in context: Context) -> MacsEntry { MacsEntry(date: Date(), snapshot: .demo(Date()), family: context.family) }

    func getSnapshot(in context: Context, completion: @escaping (MacsEntry) -> Void) {
        if context.isPreview { return completion(MacsEntry(date: Date(), snapshot: .demo(Date()), family: context.family)) }
        completion(MacsEntry(date: Date(), snapshot: PhoneShared.current(reader: nil), family: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MacsEntry>) -> Void) {
        let family = context.family
        Task.detached(priority: .utility) {
            let reader = await PhoneShared.reader
            let snapshot = PhoneShared.current(reader: reader)
            let now = Date()
            let dates = RemoteStatus.phoneTimeline(snapshot?.shown(at: now) ?? [], from: now)
            let entries = dates.map { MacsEntry(date: $0, snapshot: snapshot, family: family) }
            completion(Timeline(entries: entries, policy: .after(now + 15 * 60)))
        }
    }
}

struct MacsWidgetView: View {
    let entry: MacsEntry
    /// The size to draw, where it is not the widget's own (the app's gallery).
    var size: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var widgetFamily

    var body: some View {
        let family = size ?? widgetFamily
        Group {
            switch (family, entry.content) {
            case (.accessoryCircular, .accessory(let summary)): Circular(summary: summary)
            case (.accessoryRectangular, .accessory(let summary)): Rectangular(summary: summary)
            case (.accessoryInline, .accessory(let summary)): Inline(summary: summary)
            case (.systemSmall, .home(let macs, let waiting, _)): Small(macs: macs, waiting: waiting, now: entry.date, judged: entry.judged)
            case (.systemMedium, .home(let macs, _, _)): Medium(macs: macs, now: entry.date, judged: entry.judged)
            case (.systemLarge, .home(let macs, let waiting, let meter)):
                Large(macs: macs, waiting: waiting, meter: meter, now: entry.date, judged: entry.judged)
            default: Empty(family: family)
            }
        }
        .fontDesign(.rounded)
        .privacySensitive()
        .widgetURL(destination(family))
        .containerBackground(for: .widget) { Color.black }
    }

    private func destination(_ family: WidgetFamily) -> URL? {
        switch entry.content {
        case .accessory(let summary): return summary.waiting > 0 ? PhoneRoute.agents.url : PhoneRoute.overview.url
        case .home(let macs, let waiting, _):
            if waiting > 0 { return PhoneRoute.agents.url }
            if family == .systemSmall, let mac = macs.first { return PhoneRoute.device(mac.id).url }
            return PhoneRoute.overview.url
        case nil: return nil
        }
    }
}

/// No folder chosen yet.
private struct Empty: View {
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryInline || family == .accessoryCircular || family == .accessoryRectangular {
            Image(systemName: "desktopcomputer")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "desktopcomputer").font(.system(size: 26)).foregroundStyle(Tint.secondary)
                Text(Words.t("Open DeskDash to check iCloud sync."))
                    .font(.dash(13, .semibold)).foregroundStyle(Tint.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Small (and StandBy): the Mac that matters most, or how many sessions wait across all of them.
private struct Small: View {
    let macs: [RemoteStatus]
    let waiting: Int
    let now: Date
    let judged: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if waiting > 0 {
                Text("\(waiting)").font(.dash(54, .heavy)).foregroundStyle(Tint.waiting)
                Text(Words.t("need you")).font(.dash(15, .heavy)).foregroundStyle(Tint.waiting)
                Spacer(minLength: 0)
                ForEach(macs, id: \.id) { mac in
                    MacTitle(mac: mac, now: now, size: 13, judged: judged)
                }
            } else if let mac = macs.first {
                MacCard(mac: mac, now: now, judged: judged)
            } else {
                Text(Words.t("No visible reports")).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Medium: up to three Macs side by side.
private struct Medium: View {
    let macs: [RemoteStatus]
    let now: Date
    let judged: Date

    var body: some View {
        HStack(spacing: 8) {
            ForEach(macs, id: \.id) { mac in Link(destination: PhoneRoute.device(mac.id).url) { Column(mac: mac, now: now, judged: judged) }.buttonStyle(.plain) }
            if macs.isEmpty {
                Text(Words.t("No visible reports")).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
    }
}

/// A Mac as a narrow column: name, CPU and memory as figures, a dot for waiting.
private struct Column: View {
    let mac: RemoteStatus
    let now: Date
    let judged: Date

    var body: some View {
        let offline = mac.offline(at: judged)
        VStack(alignment: .leading, spacing: 3) {
            MacTitle(mac: mac, now: now, size: 13, judged: judged)
            if offline {
                Spacer(minLength: 0)
                Text(Say.stale(mac, at: judged)).font(.dash(16)).foregroundStyle(Tint.secondary)
                Text(Say.ago(mac.written, now: now)).font(.dash(11, .medium)).foregroundStyle(Tint.secondary)
            } else {
                if mac.offline(at: now) {  // the figures are from the last read: say how old
                    Text(Say.ago(mac.written, now: now)).font(.dash(11, .medium)).foregroundStyle(Tint.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                if let s = mac.system {
                    row("CPU", s.cpu, ReportSignal.load(s.cpu).tint)
                    row(Words.t("MEM"), s.reportedMemory, s.memorySignal.tint)
                }
                if let waiting = mac.reportedActivity?.waiting, waiting > 0 {
                    Text(Words.t("%d waiting", waiting)).font(.dash(12, .heavy)).foregroundStyle(Tint.waiting).lineLimit(1)
                } else if let b = mac.battery {
                    Label(Say.percent(b.level), systemImage: b.onPower ? "battery.100.bolt" : "battery.50")
                        .font(.dash(12, .semibold)).foregroundStyle(Tint.secondary)
                } else {
                    Text(" ").font(.dash(12))
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Tint.panel))
    }

    private func row(_ title: String, _ share: Double?, _ tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title).font(.dash(11, .semibold)).foregroundStyle(Tint.secondary).lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            Text(share.map(Say.percent) ?? "—").font(.dash(22, .heavy)).foregroundStyle(tint).lineLimit(1).fixedSize()
        }
    }
}

/// Large: the Macs, then the sessions waiting, then the tightest plan limit.
private struct Large: View {
    let macs: [RemoteStatus]
    let waiting: Int
    let meter: Meter?
    let now: Date
    let judged: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if macs.isEmpty {
                Text(Words.t("No visible reports")).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<Int(ceil(Double(macs.count) / 2)), id: \.self) { r in
                    GridRow {
                        ForEach(0..<2, id: \.self) { c in
                            let i = r * 2 + c
                            if i < macs.count { Link(destination: PhoneRoute.device(macs[i].id).url) { Column(mac: macs[i], now: now, judged: judged) }.buttonStyle(.plain) } else { Color.clear }
                        }
                    }
                }
            }
            if waiting > 0 {
                // A shared title is for the app. The widget only needs the reconciled count.
                Label(Words.t("All Macs · %d waiting", waiting), systemImage: "hand.raised.fill")
                    .font(.dash(15, .heavy)).foregroundStyle(Tint.waiting)
                    .lineLimit(1).minimumScaleFactor(0.7)
            } else if let meter {
                MeterBar(meter: meter, now: now, size: 13)
            }
        }
    }
}

// MARK: the Lock Screen

/// Lock Screen surfaces receive counts only, including when notification previews are allowed.
private struct Circular: View {
    let summary: ReportSummary

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: summary.waiting > 0 ? "hand.raised.fill" : "desktopcomputer")
                    .font(.system(size: 12, weight: .bold))
                Text("\(summary.waiting > 0 ? summary.waiting : summary.recent)")
                    .font(.dash(20, .heavy))
            }
        }
        .widgetAccentable()
    }
}

private struct Rectangular: View {
    let summary: ReportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(Words.t("%d recent reports", summary.recent), systemImage: "desktopcomputer")
                .font(.dash(14, .heavy))
            if summary.stale > 0 {
                Label(Words.t("%d delayed reports", summary.stale), systemImage: "clock")
            }
            if summary.waiting > 0 || summary.activityCoverage == .complete {
                Label(Words.t("%d waiting", summary.waiting), systemImage: "hand.raised.fill")
            }
        }
        .font(.dash(13, .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .widgetAccentable()
    }
}

private struct Inline: View {
    let summary: ReportSummary

    var body: some View {
        if summary.waiting > 0 {
            Label(Words.t("%d waiting", summary.waiting), systemImage: "hand.raised.fill")
        } else {
            Label(Words.t("%d recent reports", summary.recent), systemImage: "desktopcomputer")
        }
    }
}

struct MacsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "deskdash.phone.macs", provider: MacsProvider()) { entry in
            MacsWidgetView(entry: entry)
        }
        .configurationDisplayName(Words.t("Your Macs"))
        .description(Words.t("Your Macs' load, battery and the sessions that need you."))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

#if !WIDGET_PREVIEW
@main
#endif
struct PhoneWidgets: WidgetBundle {
    var body: some Widget {
        MacsWidget()
    }
}

#if WIDGET_PREVIEW
/// Every size the widget comes in, drawn by the app itself (`-gallery`), for looking at them all at once: the widget's
/// own views, compiled into the app with -D WIDGET_PREVIEW (scripts/build-phone.sh). Sizes are an iPhone 17 Pro's.
struct WidgetGallery: View {
    let snapshot: PhoneSnapshot?
    let now: Date

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 18) {
                    frame(.systemSmall, 170, 170)
                    VStack(alignment: .leading, spacing: 12) {
                        frame(.accessoryCircular, 76, 76, lock: true)
                        frame(.accessoryRectangular, 172, 76, lock: true)
                    }
                }
                frame(.accessoryInline, 300, 24, lock: true)
                frame(.systemMedium, 364, 170)
                frame(.systemLarge, 364, 382)
            }
            .padding(20)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.35), Color(red: 0.32, green: 0.2, blue: 0.3)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private func frame(_ family: WidgetFamily, _ w: CGFloat, _ h: CGFloat, lock: Bool = false) -> some View {
        MacsWidgetView(entry: MacsEntry(date: now, snapshot: snapshot, family: family), size: family)
            .foregroundStyle(lock ? Color.white : Tint.text)
            .padding(lock ? 0 : 14)
            .frame(width: w, height: h)
            .background(lock ? AnyView(Color.white.opacity(0.12)) : AnyView(Color.black))
            .clipShape(RoundedRectangle(cornerRadius: lock ? 12 : 22, style: .continuous))
    }
}
#endif
