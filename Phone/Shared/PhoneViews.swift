import SwiftUI

// The pieces the iPhone app's display and its widgets both draw: the dock screen's colors (Widget/Extension/Common.swift),
// rings for a share, a Mac's card. Meaning is carried by color as well as by text, as on the dock screen.

enum Tint {
    static let text = Color(white: 0.96)
    static let secondary = Color(white: 0.62)
    static let faint = Color(white: 0.22)
    static let panel = Color(white: 0.09)
    static let up = Color(red: 0.19, green: 0.84, blue: 0.35)
    static let waiting = Color(red: 1.0, green: 0.7, blue: 0.0)
    static let down = Color(red: 1.0, green: 0.3, blue: 0.26)
    static let working = Color(red: 0.26, green: 0.62, blue: 1.0)
    static let idle = Color(white: 0.4)

    /// A load: green, amber from 70%, red from 90%.
    static func load(_ share: Double) -> Color { share >= 0.9 ? down : share >= 0.7 ? waiting : up }

    static func state(_ state: String) -> Color {
        switch state {
        case "waiting": waiting
        case "working": working
        case "done": up
        case "failed", "interrupted": down
        case "replyEnded", "cancelled", "unknown", "other": secondary
        default: idle
        }
    }

    static func level(_ level: Meter.Level) -> Color {
        switch level {
        case .ok: up
        case .low, .runningOut: waiting
        case .critical: down
        }
    }
}

extension Font {
    static func dash(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

enum Say {
    static func stale(_ mac: RemoteStatus, at now: Date) -> String {
        ReportMark(mac, at: now).title
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    static func bytes(_ n: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .memory)
    }

    static func tokens(_ n: Int) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: "%.1fB", d / 1e9) }
        if d >= 1e6 { return String(format: "%.0fM", d / 1e6) }
        if d >= 1e3 { return String(format: "%.0fK", d / 1e3) }
        return "\(n)"
    }

    /// "3 min ago", in the chosen language.
    static func ago(_ date: Date, now: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Words.locale
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: now)
    }

    static func state(_ state: String) -> String {
        switch state {
        case "waiting": Words.t("need you")
        case "working": Words.t("working")
        case "done": Words.t("done")
        case "failed": Words.t("[agent] Failed")
        case "cancelled": Words.t("[agent] Cancelled")
        case "interrupted": Words.t("[agent] Interrupted")
        case "replyEnded": Words.t("[agent] Reply ended")
        case "unknown": Words.t("[agent] Unknown")
        case "idle": Words.t("idle")
        default: Words.t("[agent] Unknown")
        }
    }
}

/// A share as a ring, its figure in the middle.
struct Ring: View {
    let share: Double?
    let color: Color
    var width: CGFloat = 8
    var label: String? = nil
    var figureSize: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().stroke(Tint.faint, lineWidth: width)
            Circle().trim(from: 0, to: max(0, min(1, share ?? 0)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(share.map(Say.percent) ?? "—").font(.dash(figureSize)).foregroundStyle(Tint.text)
                    .minimumScaleFactor(0.6).lineLimit(1)
                if let label {
                    Text(label).font(.dash(figureSize * 0.45, .semibold)).foregroundStyle(Tint.secondary).lineLimit(1)
                }
            }
            .padding(width + 2)
        }
    }
}

/// A line through the last 10 minutes.
struct Spark: View {
    let values: [Double?]
    let color: Color

    var body: some View {
        GeometryReader { g in
            let points = values.enumerated().compactMap { i, v in v.map { (i, $0) } }
            if points.count > 1 {
                let n = Double(max(1, values.count - 1))
                Path { p in
                    for (k, (i, v)) in points.enumerated() {
                        let pt = CGPoint(x: g.size.width * Double(i) / n, y: g.size.height * (1 - min(1, max(0, v))))
                        k == 0 ? p.move(to: pt) : p.addLine(to: pt)
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// A report mark shows recency independently from pending work.
struct MacTitle: View {
    let mac: RemoteStatus
    let now: Date
    var size: CGFloat = 17
    /// The moment to judge the Mac at, where that is not `now` (a widget: `RemoteStatus.widgetMoment`).
    var judged: Date? = nil

    var body: some View {
        let offline = mac.offline(at: judged ?? now)
        HStack(spacing: 6) {
            ReportMark(mac, at: judged ?? now).icon(max(12, size * 0.94)).foregroundStyle(offline ? Tint.idle : Tint.up)
            Text(mac.name).font(.dash(size, .heavy)).foregroundStyle(offline ? Tint.secondary : Tint.text).lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

/// One Mac: CPU and memory rings, battery, temperature, sessions waiting; offline, when it was last heard from.
struct MacCard: View {
    let mac: RemoteStatus
    let now: Date
    /// The display's size (true) or a widget's.
    var big = false
    /// The last 10 minutes of CPU under the rings, where there is room (the display).
    var history = false
    var judged: Date? = nil

    var body: some View {
        let offline = mac.offline(at: judged ?? now)
        let s: CGFloat = big ? 1.6 : 1
        VStack(alignment: .leading, spacing: 8 * s) {
            HStack {
                MacTitle(mac: mac, now: now, size: 17 * s, judged: judged)
                Spacer(minLength: 4)
                if let waiting = mac.reportedActivity?.waiting, waiting > 0, !offline {
                    WaitingBadge(count: waiting, size: 13 * s)
                }
            }
            if offline {
                Spacer(minLength: 0)
                Text(Say.stale(mac, at: judged ?? now)).font(.dash(22 * s)).foregroundStyle(Tint.secondary)
                Text(Say.ago(mac.written, now: now)).font(.dash(13 * s, .medium)).foregroundStyle(Tint.secondary)
                Spacer(minLength: 0)
            } else if let system = mac.system {
                HStack(spacing: 12 * s) {
                    Ring(share: system.cpu, color: ReportSignal.load(system.cpu).tint, width: 7 * s, label: "CPU",
                         figureSize: 17 * s)
                    Ring(share: system.reportedMemory, color: system.memorySignal.tint, width: 7 * s, label: Words.t("MEM"),
                         figureSize: 17 * s)
                }
                .frame(maxHeight: .infinity)
                if history {
                    Spark(values: system.cpuHistory, color: ReportSignal.load(system.cpu).tint).frame(height: 34 * s)
                }
                if mac.offline(at: now) {
                    Text(Say.ago(mac.written, now: now)).font(.dash(12 * s, .semibold)).foregroundStyle(Tint.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                // A narrow card drops the temperature before it cuts a figure short.
                ViewThatFits(in: .horizontal) {
                    footer(system, scale: s, temperature: true)
                    footer(system, scale: s, temperature: false)
                }
                .font(.dash(13 * s, .semibold))
                .lineLimit(1)
            }
        }
        .padding(12 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16 * s).fill(Tint.panel))
    }

    private func footer(_ system: WidgetFeed.System, scale s: CGFloat, temperature: Bool) -> some View {
        HStack(spacing: 10 * s) {
            if temperature, let t = system.temperature {
                chip("\(Int(t.rounded()))°", "thermometer.medium")
                    .foregroundStyle(t >= 90 ? Tint.down : t >= 70 ? Tint.waiting : Tint.secondary)
            }
            if let b = mac.battery {
                // Full and on power, the plug says it all.
                chip(b.onPower && b.level >= 0.995 ? nil : Say.percent(b.level), b.onPower ? "battery.100.bolt" : "battery.50")
                    .foregroundStyle(b.level < 0.2 && !b.onPower ? Tint.down : Tint.secondary)
            }
            if let working = mac.reportedActivity?.working, working > 0 {
                chip("\(working)", "gearshape.2.fill").foregroundStyle(Tint.working)
            }
        }
    }

    private func chip(_ text: String?, _ symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            if let text { Text(text) }
        }
        .fixedSize()
    }
}

/// Sessions waiting on the person: a hand and the count, on amber.
struct WaitingBadge: View {
    let count: Int
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: size * 0.25) {
            Image(systemName: "hand.raised.fill").font(.system(size: size * 0.85, weight: .bold))
            Text("\(count)").font(.dash(size, .heavy))
        }
        .foregroundStyle(.black)
        .padding(.horizontal, size * 0.5).padding(.vertical, size * 0.15)
        .background(Capsule().fill(Tint.waiting))
        .fixedSize()
        .accessibilityLabel(Words.t("%d waiting", count))
    }
}

/// A plan meter as a bar: what is left, colored by how it is going.
struct MeterBar: View {
    let meter: Meter
    let now: Date
    var size: CGFloat = 15

    var body: some View {
        let r = meter.reading(at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(meter.label.map { "\(meter.name) · \($0)" } ?? meter.name)
                    .font(.dash(size, .semibold)).foregroundStyle(Tint.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(r.rolled ? Words.t("Awaiting fresh usage") : meter.figure(r))
                    .font(.dash(r.rolled ? size : size * 1.4)).foregroundStyle(r.rolled ? Tint.text : Tint.level(r.level))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Tint.faint)
                    Capsule().fill(Tint.level(r.level)).frame(width: g.size.width * (r.left ?? 0))
                    if let pace = r.pace {
                        Rectangle().fill(Tint.text).frame(width: 2).offset(x: g.size.width * pace - 1)
                    }
                }
            }
            .frame(height: size * 0.55)
        }
    }
}

extension ReportedWork {
    func subtitle(now: Date) -> String {
        guard let detail else { return Words.t("Last report %@", Say.ago(reported, now: now)) }
        return detail.project.isEmpty ? mac : "\(mac) · \(detail.project)"
    }

    func trailing(now: Date) -> String {
        if let detail { return Say.ago(detail.since, now: now) }
        return Words.t("%d sessions", count)
    }
}
