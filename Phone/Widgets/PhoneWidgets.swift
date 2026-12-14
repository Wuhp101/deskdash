import SwiftUI
import WidgetKit

// The iPhone's deskdash widgets (docs/iphone.md): the Macs on the Home Screen, in StandBy and on the Lock Screen. Each
// timeline reads the shared folder itself where iOS lets it (the bookmark the app made), else what the app last read
// (snapshot.json in the app group), and asks again in 15 minutes; the app also redraws them while it shows.

struct MacsEntry: TimelineEntry {
    let date: Date
    let snapshot: PhoneSnapshot?
}

struct MacsProvider: TimelineProvider {
    func placeholder(in context: Context) -> MacsEntry { MacsEntry(date: Date(), snapshot: .demo(Date())) }

    func getSnapshot(in context: Context, completion: @escaping (MacsEntry) -> Void) {
        if context.isPreview { return completion(MacsEntry(date: Date(), snapshot: .demo(Date()))) }
        completion(MacsEntry(date: Date(), snapshot: PhoneShared.current(readFolder: false)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MacsEntry>) -> Void) {
        let now = Date()
        let snapshot = PhoneShared.current(readFolder: true)
        // The same numbers, redrawn each 5 minutes so "offline" and "3 min ago" stay true between reads.
        let entries = (0..<3).map { MacsEntry(date: now + Double($0) * 300, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now + 15 * 60)))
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
            if let snapshot = entry.snapshot {
                switch family {
                case .accessoryCircular: Circular(snapshot: snapshot, now: entry.date)
                case .accessoryRectangular: Rectangular(snapshot: snapshot, now: entry.date)
                case .accessoryInline: Inline(snapshot: snapshot, now: entry.date)
                case .systemSmall: Small(snapshot: snapshot, now: entry.date)
                case .systemMedium: Medium(snapshot: snapshot, now: entry.date)
                default: Large(snapshot: snapshot, now: entry.date)
                }
            } else {
                Empty(family: family)
            }
        }
        .fontDesign(.rounded)
        .widgetURL(destination(family))
        .containerBackground(for: .widget) { Color.black }
    }

    private func destination(_ family: WidgetFamily) -> URL? {
        guard let s = entry.snapshot else { return nil }
        if s.waiting(at: entry.date) > 0 { return URL(string: "deskdash-phone://agents") }
        if family == .systemSmall, let mac = s.shown(at: entry.date).first { return DeviceLink(mac.id).url }
        return URL(string: "deskdash-phone://overview")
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
                Text(Words.t("Open deskdash to choose the folder the Macs write to."))
                    .font(.dash(13, .semibold)).foregroundStyle(Tint.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Small (and StandBy): the Mac that matters most, or how many sessions wait across all of them.
private struct Small: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let macs = snapshot.shown(at: now)
        let waiting = snapshot.waiting(at: now)
        VStack(alignment: .leading, spacing: 4) {
            if waiting > 0 {
                Text("\(waiting)").font(.dash(54, .heavy)).foregroundStyle(Tint.waiting)
                Text(Words.t("need you")).font(.dash(15, .heavy)).foregroundStyle(Tint.waiting)
                Spacer(minLength: 0)
                ForEach(macs.filter { !$0.offline(at: now) && ($0.agents?.waiting ?? 0) > 0 }.prefix(2), id: \.id) { mac in
                    MacTitle(mac: mac, now: now, size: 13)
                }
            } else if let mac = macs.first {
                MacCard(mac: mac, now: now)
            } else {
                Text(Words.t("No Mac has written here yet")).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Medium: up to three Macs side by side.
private struct Medium: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let macs = Array(snapshot.shown(at: now).prefix(3))
        HStack(spacing: 8) {
            ForEach(macs, id: \.id) { mac in Link(destination: DeviceLink(mac.id).url) { Column(mac: mac, now: now) }.buttonStyle(.plain) }
            if macs.isEmpty {
                Text(Words.t("No Mac has written here yet")).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
    }
}

/// A Mac as a narrow column: name, CPU and memory as figures, a dot for waiting.
private struct Column: View {
    let mac: RemoteStatus
    let now: Date

    var body: some View {
        let offline = mac.offline(at: now)
        VStack(alignment: .leading, spacing: 3) {
            MacTitle(mac: mac, now: now, size: 13)
            if offline {
                Spacer(minLength: 0)
                Text(Say.stale(mac, at: now)).font(.dash(16)).foregroundStyle(Tint.secondary)
                Text(Say.ago(mac.written, now: now)).font(.dash(11, .medium)).foregroundStyle(Tint.secondary)
            } else if let s = mac.system {
                Spacer(minLength: 0)
                row("CPU", s.cpu, ReportSignal.load(s.cpu).tint)
                row(Words.t("MEM"), s.reportedMemory, s.memorySignal.tint)
                if let waiting = mac.agents?.waiting, waiting > 0 {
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
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let macs = Array(snapshot.shown(at: now).prefix(4))
        let waiting = snapshot.sessions(at: now).filter { $0.session.state == "waiting" }
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<Int(ceil(Double(macs.count) / 2)), id: \.self) { r in
                    GridRow {
                        ForEach(0..<2, id: \.self) { c in
                            let i = r * 2 + c
                            if i < macs.count { Link(destination: DeviceLink(macs[i].id).url) { Column(mac: macs[i], now: now) }.buttonStyle(.plain) } else { Color.clear }
                        }
                    }
                }
            }
            if !waiting.isEmpty {
                ForEach(Array(waiting.prefix(2).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(Tint.waiting).frame(width: 4, height: 26)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.session.name).font(.dash(13, .heavy)).foregroundStyle(Tint.text).lineLimit(1)
                            Text(item.mac).font(.dash(11, .medium)).foregroundStyle(Tint.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(Say.ago(item.session.since, now: now)).font(.dash(11, .medium)).foregroundStyle(Tint.waiting)
                    }
                }
            } else if let meter = snapshot.meters.min(by: { $0.reading(at: now).tightness < $1.reading(at: now).tightness }) {
                MeterBar(meter: meter, now: now, size: 13)
            }
        }
    }
}

// MARK: the Lock Screen

/// The sessions waiting, in a ring; a check when none.
private struct Circular: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let waiting = snapshot.waiting(at: now)
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: waiting > 0 ? "hand.raised.fill" : "checkmark").font(.system(size: 12, weight: .bold))
                Text(waiting > 0 ? "\(waiting)" : "\(snapshot.shown(at: now).filter { !$0.offline(at: now) }.count)")
                    .font(.dash(20, .heavy))
            }
        }
        .widgetAccentable()
    }
}

/// Each Mac on a line: name, CPU, waiting.
private struct Rectangular: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(snapshot.shown(at: now).prefix(3), id: \.id) { mac in
                HStack(spacing: 4) {
                    Text(mac.name).font(.dash(13, .semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    if mac.offline(at: now) {
                        Text(Say.stale(mac, at: now)).font(.dash(12, .medium))
                    } else {
                        if let w = mac.agents?.waiting, w > 0 {
                            Image(systemName: "hand.raised.fill").font(.system(size: 10))
                            Text("\(w)").font(.dash(13, .heavy))
                        }
                        Text(Say.percent(mac.system?.cpu ?? 0)).font(.dash(13, .heavy))
                    }
                }
            }
        }
        .widgetAccentable()
    }
}

private struct Inline: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let waiting = snapshot.waiting(at: now)
        let online = snapshot.shown(at: now).filter { !$0.offline(at: now) }.count
        if waiting > 0 {
            Label(Words.t("%d waiting", waiting), systemImage: "hand.raised.fill")
        } else {
            Label(Words.t("%d online", online), systemImage: "desktopcomputer")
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
        let entry = MacsEntry(date: now, snapshot: snapshot)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 18) {
                    frame(entry, .systemSmall, 170, 170)
                    VStack(alignment: .leading, spacing: 12) {
                        frame(entry, .accessoryCircular, 76, 76, lock: true)
                        frame(entry, .accessoryRectangular, 172, 76, lock: true)
                    }
                }
                frame(entry, .accessoryInline, 300, 24, lock: true)
                frame(entry, .systemMedium, 364, 170)
                frame(entry, .systemLarge, 364, 382)
            }
            .padding(20)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.35), Color(red: 0.32, green: 0.2, blue: 0.3)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private func frame(_ entry: MacsEntry, _ family: WidgetFamily, _ w: CGFloat, _ h: CGFloat, lock: Bool = false) -> some View {
        MacsWidgetView(entry: entry, size: family)
            .foregroundStyle(lock ? Color.white : Tint.text)
            .padding(lock ? 0 : 14)
            .frame(width: w, height: h)
            .background(lock ? AnyView(Color.white.opacity(0.12)) : AnyView(Color.black))
            .clipShape(RoundedRectangle(cornerRadius: lock ? 12 : 22, style: .continuous))
    }
}
#endif
