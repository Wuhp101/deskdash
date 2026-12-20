import SwiftUI

// These cards belong to the handheld display. StandBy and WidgetKit keep their own layouts.
enum Ink {
    static let mint = Color(red: 0.32, green: 0.89, blue: 0.75)
    static let sky = Color(red: 0.45, green: 0.74, blue: 1)
    static let amber = Color(red: 1, green: 0.76, blue: 0.38)
    static let muted = Color(red: 0.65, green: 0.71, blue: 0.79)
    static let panel = Color(red: 0.081, green: 0.106, blue: 0.145)
    static let line = Color.white.opacity(0.085)

    static func tone(_ state: String) -> Color {
        switch state {
        case "waiting": amber
        case "working": sky
        case "done": mint
        case "failed", "interrupted": Tint.down
        default: muted
        }
    }
}

extension View {
    func plate(_ accent: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return background {
            shape.fill(Ink.panel)
                .overlay(shape.fill(LinearGradient(colors: [accent.opacity(0.075), .clear],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(shape.strokeBorder(Ink.line))
        }
    }
}

private extension DynamicTypeSize {
    func reading(_ size: CGFloat, _ style: Font.TextStyle, _ weight: Font.Weight = .bold) -> Font {
        self > .large ? .system(style, design: .rounded, weight: weight) : .dash(size, weight)
    }
}

struct PortraitHeading: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: PhoneModel
    let page: DisplayPage
    let narrow: Bool
    private var compact: Bool { narrow || typeSize > .large }

    private var title: String {
        switch page {
        case .board: Words.t("My board")
        case .overview: Words.t("Your Macs")
        case .agents: Words.t("Agents")
        case .tokens: Words.t("Tokens")
        case .limits:
            // With a group of the owner's own meters on it (a job's progress), the page is no longer only plan limits.
            MeterGroup.split(model.snapshot?.meters(at: model.now) ?? []).groups.isEmpty
                ? Words.t("Plan limits") : Words.t("Progress and limits")
        case .mac(let id): model.snapshot?.shown(at: model.now).first { $0.id == id }?.name ?? Words.t("System")
        }
    }

    var body: some View {
        let now = model.now
        let snapshot = model.snapshot
        let online = snapshot.map { data in data.shown(at: now).filter { !data.offline($0, at: now) }.count } ?? 0
        let waiting: Int = {
            if case .mac(let id) = page {
                guard let mac = snapshot?.shown(at: now).first(where: { $0.id == id }), !mac.offline(at: now) else { return 0 }
                return mac.reportedActivity?.waiting ?? 0
            }
            return snapshot?.waiting(at: now) ?? 0
        }()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(now, format: .dateTime.hour().minute()).font(typeSize.reading(19, .headline)).monospacedDigit()
                if snapshot?.demo == true {
                    Text(Words.t("SAMPLE")).font(typeSize.reading(11, .caption2)).foregroundStyle(Ink.muted)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Ink.line, in: Capsule())
                }
                Spacer(minLength: 0)
                if typeSize <= .large { Freshness(model: model, size: 12) }
                Button { model.showSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 19, weight: .medium))
                        .frame(width: 36, height: 36).background(Ink.line, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Words.t("Settings"))
            }
            if typeSize > .large {
                Freshness(model: model, size: 12, enlarged: true)
            }
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Text(title).font(typeSize.reading(32, .largeTitle, .heavy)).accessibilityAddTraits(.isHeader).minimumScaleFactor(0.75)
                    .lineLimit(compact ? 2 : 1)
                if !compact { Spacer(minLength: 0) }
                HStack(spacing: 10) {
                    if waiting > 0 && page != .agents {
                        Button { model.inspect(.agents) } label: {
                            Label(page == .board ? Words.t("All Macs · %d waiting", waiting) : Words.t("%d waiting", waiting), systemImage: "hand.raised.fill")
                                .foregroundStyle(Ink.amber)
                        }.buttonStyle(.plain)
                    }
                    if page == .overview {
                        HStack(spacing: 5) {
                            Circle().fill(online == 0 ? Ink.muted : Ink.mint).frame(width: 7, height: 7)
                            Text(Words.t("%d recent reports", online))
                        }.foregroundStyle(Ink.muted)
                    } else if page == .agents {
                        Text(snapshot?.activityNotice(at: now)
                             ?? Words.t("[portrait] Sessions · %d", ReportedWork.total(snapshot?.work(at: now) ?? [])))
                            .foregroundStyle(Ink.muted)
                    }
                }
            }
            .lineLimit(2).font(typeSize.reading(14, .subheadline, .semibold)).minimumScaleFactor(0.75)
        }
        .foregroundStyle(Tint.text).padding(.horizontal, 3).padding(.bottom, 7)
    }
}

struct PortraitMacs: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let snapshot: PhoneSnapshot
    let now: Date
    let open: (DisplayPage) -> Void
    var includeWork = false

    var body: some View {
        let macs = snapshot.shown(at: now)
        if macs.isEmpty {
            NoMacs(snapshot: snapshot)
        } else {
            GeometryReader { bounds in
                ScrollView {
                    let columns = macs.count > 1 && bounds.size.width >= 720 && !typeSize.isAccessibilitySize ? 2 : 1
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), spacing: 12) {
                        ForEach(macs) { mac in
                            Button { open(.mac(mac.id)) } label: {
                                PortraitDevice(mac: mac, now: now, offline: snapshot.offline(mac, at: now),
                                           roomy: macs.count <= 3 && bounds.size.height > 560).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 6)
                    if includeWork {
                        Text(Words.t("Agents")).font(typeSize.reading(24, .title2, .heavy))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 16).accessibilityAddTraits(.isHeader)
                        PortraitWork(snapshot: snapshot, now: now).groupsView
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

private struct PortraitDevice: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private var stacked: Bool { typeSize >= .xxLarge }

    let mac: RemoteStatus
    let now: Date
    let offline: Bool
    let roomy: Bool

    var body: some View {
        let tone = offline ? Ink.muted : Ink.mint
        let waiting = mac.reportedActivity?.waiting ?? 0
        let working = mac.reportedActivity?.working ?? 0
        VStack(alignment: .leading, spacing: roomy ? 19 : 13) {
            let header = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                 : AnyLayout(HStackLayout(spacing: 11))
            header {
                ReportMark(mac, at: now).icon(24).foregroundStyle(tone)
                    .frame(width: 40, height: 40).background(tone.opacity(0.11), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text(mac.name).font(typeSize.reading(19, .title3)).foregroundStyle(offline ? Ink.muted : Tint.text)
                        .lineLimit(stacked ? nil : 2).minimumScaleFactor(0.82)
                    let details = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                                              : AnyLayout(HStackLayout(spacing: 7))
                    details {
                        Text(SettingsView.ago(mac.written, now: now))
                        if !offline {
                            if let battery = mac.battery {
                                Label(Say.percent(battery.level), systemImage: battery.onPower ? "battery.100.bolt" : "battery.50")
                                    .foregroundStyle(!battery.onPower && battery.level < 0.2 ? Ink.amber : Ink.muted)
                            }
                            if let t = mac.system?.temperature {
                                Label("\(Int(t.rounded()))°", systemImage: "thermometer.medium")
                                    .foregroundStyle(t >= 90 ? Tint.down : t >= 70 ? Ink.amber : Ink.muted)
                            }
                        }
                    }
                    .font(typeSize.reading(12, .footnote, .medium)).foregroundStyle(Ink.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                if !stacked { Spacer(minLength: 0) }
                if offline {
                    Text(Say.stale(mac, at: now)).foregroundStyle(Ink.muted)
                } else if working > 0 || waiting > 0 {
                    HStack(spacing: 7) {
                        if working > 0 {
                            Label("\(working)", systemImage: "gearshape.2.fill").foregroundStyle(Ink.sky)
                                .accessibilityLabel(Words.t("%d working", working))
                        }
                        if waiting > 0 {
                            Label("\(waiting)", systemImage: "hand.raised.fill")
                                .foregroundStyle(Ink.amber).padding(.horizontal, 9).padding(.vertical, 6)
                                .background(Ink.amber.opacity(0.13), in: Capsule())
                                .accessibilityLabel(Words.t("%d waiting", waiting))
                        }
                    }
                }
            }
            .font(typeSize.reading(14, .subheadline))
            if !offline, mac.reportedActivity?.uncertain == true {
                Text(Words.t("Partial activity")).font(typeSize.reading(13, .footnote)).foregroundStyle(Ink.amber)
            }
            // What this Mac's own group of meters says it is doing (a job's progress), as the limits page headlines it.
            if !offline, let head = MeterGroup.split(mac.meters?.all ?? []).groups.first?.meters.first {
                let tone = Tint.level(head.reading(at: now).level)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(tone).frame(width: 8, height: 8)
                    Text(verbatim: head.name).foregroundStyle(Ink.muted).lineLimit(1)
                    Text(verbatim: MeterGroup.headline(head, at: now)).foregroundStyle(tone).monospacedDigit().lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(typeSize.reading(15, .subheadline, .semibold)).minimumScaleFactor(0.8)
            }
            if !offline, let system = mac.system {
                let metrics = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                                      : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
                metrics {
                    metric(Words.t("CPU"), system.cpu, tone: ReportSignal.load(system.cpu).tint)
                    metric(Words.t("Memory"), system.reportedMemory, tone: system.memorySignal.tint)
                    if system.cpuHistory.compactMap({ $0 }).count > 1 {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(Words.t("CPU, 10 MIN")).font(typeSize.reading(11, .caption, .semibold)).foregroundStyle(Ink.muted)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            PortraitTrend(values: system.cpuHistory).frame(height: roomy ? 49 : 35)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(roomy ? 19 : 16).plate(offline ? .clear : Ink.sky)
    }

    private func metric(_ title: String, _ share: Double?, tone: Color) -> some View {
        let fraction = min(1, max(0, share ?? 0))
        let tint = tone
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(typeSize.reading(12, .footnote, .semibold)).foregroundStyle(Ink.muted)
            Text(share.map(Say.percent) ?? "—").font(typeSize.reading(roomy ? 31 : 26, .title)).foregroundStyle(Tint.text)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            GeometryReader { g in
                Capsule().fill(Ink.line).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: g.size.width * fraction)
                }
            }.frame(height: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct PortraitTrend: View {
    let values: [Double?]
    var color = Ink.mint
    var body: some View {
        GeometryReader { g in
            let points = values.enumerated().compactMap { i, v in
                v.map { CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)),
                                y: g.size.height * (1 - min(1, max(0, $0)))) }
            }
            if let first = points.first, let last = points.last {
                Path { path in
                    path.move(to: first)
                    path.addLines(points)
                    path.addLine(to: CGPoint(x: last.x, y: g.size.height))
                    path.addLine(to: CGPoint(x: first.x, y: g.size.height))
                    path.closeSubpath()
                }.fill(LinearGradient(colors: [color.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                Spark(values: values, color: color)
            }
        }
    }
}

struct PortraitWork: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    private var stacked: Bool { typeSize > .large }
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        ScrollView { groupsView }
            .scrollBounceBehavior(.basedOnSize)
    }

    var waitingOnly = false

    var groupsView: some View {
        let sessions = snapshot.work(at: now).filter { !waitingOnly || $0.state == "waiting" }
        let states = WidgetFeed.Session.states
        let groups = Dictionary(grouping: sessions) { states.contains($0.state) ? $0.state : "unknown" }
        return VStack(spacing: 22) {
            ForEach(states, id: \.self) { state in
                if let items = groups[state] {
                    let tone = Ink.tone(state)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: symbol(state)).accessibilityHidden(true)
                            Text(state == "waiting" ? Words.t("[portrait] Needs attention") : Say.state(state))
                            Text("\(ReportedWork.total(items))").font(typeSize.reading(13, .footnote)).fixedSize()
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(tone.opacity(0.12), in: Capsule())
                        }
                        .font(typeSize.reading(17, .headline)).foregroundStyle(tone).padding(.leading, 5)
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                                if index > 0 { Rectangle().fill(Ink.line).frame(height: 1).padding(.leading, 48) }
                                row(item, tone: tone)
                            }
                        }
                        .padding(.horizontal, 15).plate(tone)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func symbol(_ state: String) -> String {
        switch state {
        case "waiting": "hand.raised.fill"
        case "working": "waveform"
        case "done": "checkmark.circle.fill"
        case "failed": "exclamationmark.triangle"
        case "cancelled": "xmark.circle"
        case "interrupted": "pause.circle"
        case "replyEnded": "text.bubble"
        case "unknown": "questionmark.circle"
        default: "pause.circle.fill"
        }
    }

    private func row(_ item: ReportedWork, tone: Color) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                             : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Image(systemName: item.detail == nil ? "desktopcomputer" : item.detail?.kind == "claude" ? "sparkles" : "terminal")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(tone)
                .frame(width: 36, height: 36).background(tone.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.detail?.name ?? item.mac).font(typeSize.reading(18, .headline)).foregroundStyle(Tint.text)
                    .lineLimit(stacked ? nil : 2).fixedSize(horizontal: false, vertical: true)
                Text(item.subtitle(now: now))
                    .font(typeSize.reading(14, .subheadline, .medium)).foregroundStyle(Ink.muted).lineLimit(stacked ? nil : 2)
            }
            if !stacked { Spacer(minLength: 0) }
            Text(item.trailing(now: now)).font(typeSize.reading(13, .footnote, .semibold))
                .foregroundStyle(item.state == "waiting" ? tone : Ink.muted).fixedSize(horizontal: !stacked, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 17)
        .accessibilityElement(children: .combine)
    }
}

struct PortraitPager: View {
    @ObservedObject var model: PhoneModel
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            Button { model.step(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(Words.t("Back"))
            if model.settings.turns {
                Button { model.paused.toggle(); model.deferTurn() } label: {
                    Image(systemName: model.paused ? "play.fill" : "pause.fill")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(model.paused ? Words.t("Resume rotation") : Words.t("Pause rotation"))
            }
            if count <= 7 {
                HStack(spacing: 6) {
                    ForEach(0..<count, id: \.self) { i in
                        Capsule().fill(i == model.page ? Ink.mint : Ink.muted.opacity(0.35))
                            .frame(width: i == model.page ? 20 : 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(model.page + 1) / \(count)")
            } else {
                Text("\(model.page + 1) / \(count)").font(.dash(14))
            }
            Button { model.step(1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(Words.t("Next"))
        }
        .font(.system(size: 15, weight: .bold)).foregroundStyle(Ink.muted)
    }
}

struct PortraitLimits: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        ScrollView { rows(snapshot.meters(at: now)) }
            .scrollBounceBehavior(.basedOnSize)
    }

    func rows(_ readings: [Meter]) -> some View {
        // A group of someone's own meters (a job's progress, say) is one thing to its owner: it stays together, in the
        // order its file gave, above the plan limits, instead of being scattered among them by how little is left.
        let groups = MeterGroup.split(readings)
        let meters = groups.rest.sorted { $0.reading(at: now).tightness < $1.reading(at: now).tightness }
        return VStack(spacing: 12) {
            ForEach(groups.groups) { group in MeterGroupCard(group: group, now: now, folds: MeterFolds.shared) }
            ForEach(Array(meters.enumerated()), id: \.offset) { _, meter in
                VStack(alignment: .leading, spacing: 9) {
                    MeterBar(meter: meter, now: now, size: 17)
                    if let updated = meter.updatedAt {
                        HStack(spacing: 6) {
                            if let source = meter.reportedBy {
                                Text(verbatim: source).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            Text(Words.t("Reported %@", Say.ago(updated, now: now))).fixedSize()
                        }
                        .font(.dash(13, .medium)).foregroundStyle(Ink.muted)
                    }
                    if let reset = meter.resetsAt, reset > now {
                        let date = reset.formatted(.dateTime.locale(Words.locale).month().day().hour().minute())
                        Label(Words.t("Resets %@", date), systemImage: "clock")
                            .font(.dash(13, .medium)).foregroundStyle(Ink.muted)
                    }
                }
                .padding(16).plate(meter.reading(at: now).rolled ? Ink.muted : Tint.level(meter.reading(at: now).level))
            }
        }
    }
}

struct ReminderReview: View {
    @ObservedObject var model: PhoneModel
    let routes: PhoneAttention

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.review = nil; model.deferTurn() } label: {
                Label(Words.t("Return"), systemImage: "chevron.left").font(.headline).frame(minHeight: 44)
            }
            ScrollView {
                if let snapshot = model.snapshot {
                    let now = model.now
                    let visible = snapshot.shown(at: now)
                    let meters = snapshot.meters(at: now)
                    let live = routes.current(visible, meters: meters, settings: model.settings, at: now)
                    VStack(alignment: .leading, spacing: 16) {
                        if live.isEmpty {
                            Text(Words.t("No matching alerts in recent reports")).foregroundStyle(Ink.muted)
                        }
                        if !live.waiting.isEmpty {
                            let filtered = PhoneSnapshot(written: snapshot.written, macs: visible.filter { live.waiting.contains($0.id) })
                            PortraitWork(snapshot: filtered, now: now, waitingOnly: true).groupsView
                        }
                        if !live.meters.isEmpty {
                            Text(Words.t("Plan limits")).font(.headline)
                            PortraitLimits(snapshot: snapshot, now: now).rows(meters.filter { live.meters.contains($0.id) })
                        }
                        ForEach(visible) { mac in
                            if let rules = live.board[mac.id] {
                                Text(mac.name).font(.headline)
                                ForEach(model.settings.boardCards.filter { rules[$0] != nil }, id: \.self) { card in
                                    PhoneBoardPage(model: model, snapshot: snapshot, wide: false).tile(card, mac: mac, at: now)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 760, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }
}


/// Meters a file put in one group, other than the built-in plans': shown as one card.
struct MeterGroup: Identifiable {
    let id: String
    let meters: [Meter]

    static func isBuiltIn(_ group: String) -> Bool { group.hasPrefix("claude") || group.hasPrefix("chatgpt") }

    private static func count(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// "6 / 6 jobs" for an amount with a limit; otherwise the meter's usual figure.
    static func amount(_ meter: Meter, at now: Date) -> String {
        let unit = meter.unit.map { " " + $0 } ?? ""
        if meter.kind != .window, let limit = meter.limit { return "\(count(meter.value)) / \(count(limit))\(unit)" }
        return meter.figure(meter.reading(at: now))
    }

    /// The first meter of a group, as a sentence: its label and amount, or at 0 the label alone ("Stopped").
    static func headline(_ head: Meter, at now: Date) -> String {
        head.value == 0 ? (head.label ?? head.figure(head.reading(at: now)))
                        : "\(head.label.map { $0 + " " } ?? "")\(amount(head, at: now))"
    }

    /// The groups of two or more meters, in the order they first appear, and every other meter.
    static func split(_ meters: [Meter]) -> (groups: [MeterGroup], rest: [Meter]) {
        var order: [String] = []
        var members: [String: [Meter]] = [:]
        for meter in meters {
            guard let group = meter.group, !isBuiltIn(group) else { continue }
            if members[group] == nil { order.append(group) }
            members[group, default: []].append(meter)
        }
        let kept = order.filter { (members[$0]?.count ?? 0) > 1 }
        let rest = meters.filter { meter in !(meter.group.map(kept.contains) ?? false) }
        return (kept.map { MeterGroup(id: $0, meters: members[$0] ?? []) }, rest)
    }
}

/// Which group cards are folded to their headline; kept across launches.
final class MeterFolds: ObservableObject {
    static let shared = MeterFolds()
    @Published private(set) var folded: Set<String>
    private init() { folded = Set(UserDefaults.standard.stringArray(forKey: "foldedMeterGroups") ?? []) }
    func toggle(_ id: String) {
        if folded.contains(id) { folded.remove(id) } else { folded.insert(id) }
        UserDefaults.standard.set(Array(folded), forKey: "foldedMeterGroups")
    }
}

/// One group as a card: the first meter is the headline (what it is doing now, red when that has stopped), the
/// group's `plan` a line under it, then each other meter as "label   value / limit" with a bar of how far along it
/// is. A tap folds it to the headline and back.
struct MeterGroupCard: View {
    let group: MeterGroup
    let now: Date
    @ObservedObject var folds: MeterFolds

    private func amount(_ meter: Meter) -> String { MeterGroup.amount(meter, at: now) }

    var body: some View {
        let head = group.meters[0]
        let reading = head.reading(at: now)
        let tone = Tint.level(reading.level)
        let open = !folds.folded.contains(group.id)
        Button { folds.toggle(group.id) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: head.name).font(.dash(21, .bold)).foregroundStyle(Tint.text).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(Ink.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(tone).frame(width: 10, height: 10)
                    Text(verbatim: MeterGroup.headline(head, at: now))
                        .font(.dash(26, .heavy)).foregroundStyle(tone).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                if let line = head.plan, !line.isEmpty {
                    Text(verbatim: line).font(.dash(14, .medium)).foregroundStyle(Ink.muted)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                if open {
                    ForEach(Array(group.meters.dropFirst().enumerated()), id: \.offset) { _, meter in
                        let r = meter.reading(at: now)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: meter.label ?? meter.name).font(.dash(16, .semibold))
                                    .foregroundStyle(Tint.secondary).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(verbatim: amount(meter)).font(.dash(17, .bold)).foregroundStyle(Tint.text)
                                    .monospacedDigit().lineLimit(1)
                            }
                            if let left = r.left, meter.limit != nil {
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Tint.faint)
                                        Capsule().fill(Tint.level(r.level)).frame(width: g.size.width * min(1, max(0, left)))
                                    }
                                }
                                .frame(height: 6)
                            }
                        }
                    }
                }
                if let updated = head.updatedAt {
                    HStack(spacing: 6) {
                        if let source = head.reportedBy { Text(verbatim: source).lineLimit(1).truncationMode(.middle) }
                        Spacer(minLength: 0)
                        Text(Words.t("Reported %@", Say.ago(updated, now: now))).fixedSize()
                    }
                    .font(.dash(13, .medium)).foregroundStyle(Ink.muted)
                }
            }
            .padding(16).plate(tone)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(verbatim: open ? "−" : "+"))
    }
}
