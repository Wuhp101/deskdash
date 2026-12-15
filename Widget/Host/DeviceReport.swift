import SwiftUI

/// One report for both apps. A late sample is history, never a live reading.
struct DeviceReport: View {
    let mac: RemoteStatus?
    let now: Date
    let back: () -> Void

    #if os(iOS)
    @Environment(\.verticalSizeClass) private var heightClass
    private var compact: Bool { heightClass == .compact }
    #else
    private let compact = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 16) {
            HStack {
                Button(action: back) {
                    Label(Words.t("Return"), systemImage: "chevron.left")
                        .font(.headline).frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                if let mac {
                    let mark = ReportMark(mac, at: now)
                    HStack(spacing: 6) {
                        mark.icon(17).accessibilityHidden(true)
                        Text(mark.title)
                    }
                        .font(.subheadline.bold()).foregroundStyle(mac.offline(at: now) ? Color.orange : .mint)
                }
            }
            if let mac {
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 7 : 14) {
                        let header = compact ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        header {
                            Text(mac.name).font(.dash(compact ? 21 : 26, .heavy))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Words.t("Last report %@", mac.written.formatted(.dateTime.month().day().hour().minute().second().locale(Words.locale))))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let received = mac.observedAt {
                            let time = received.formatted(.dateTime.month().day().hour().minute().second().locale(Words.locale))
                            let route = switch mac.phoneDelivery {
                            case .direct: Words.t("Direct report")
                            case .relayed: Words.t("Relayed report")
                            case nil: Words.t("Delivery unknown")
                            }
                            HStack(spacing: 8) {
                                Text(route).fontWeight(.semibold)
                                Text(Words.t("First read %@", time)).monospacedDigit()
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                        }
                        if mac.offline(at: now) {
                            Text(Words.t("No recent report. Check sleep and iCloud sync. Values below are from the last report."))
                                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let system = mac.system {
                            metrics(system).opacity(mac.offline(at: now) ? 0.72 : 1)
                        }
                        let facts = compact ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                        facts {
                            if let temp = mac.system?.temperature {
                                fact(Words.t("[tile] Temperature"), value: String(format: "%.0f °C", temp))
                            }
                            if let disk = mac.system?.volumes.first(where: \.isInternal), disk.total > 0 {
                                fact(Words.t("Storage"), value: Words.t("%@ free", ByteCountFormatter.string(fromByteCount: Int64(exactly: disk.free.rounded()) ?? 0, countStyle: .file)))
                            }
                            if let battery = mac.battery {
                                fact(Words.t("Battery"), value: (battery.onPower ? "⚡︎ " : "") + percent(battery.level))
                            }
                        }.monospacedDigit()
                        if !mac.offline(at: now) {
                            fact(Words.t("Agents"), value: activityText(mac))
                            fact(Words.t("Tokens today"), value: usageText(mac))
                        }
                        ForEach(Array((mac.models ?? []).prefix(8).enumerated()), id: \.offset) { _, sample in
                            let title = HStack {
                                Text(verbatim: sample.provider.rawValue).bold()
                                Text(sample.sampled, style: .time).foregroundStyle(.secondary)
                            }
                            let detail = Text(sample.current(now) && !mac.offline(at: now)
                                              ? sample.summary : Words.t("Sample expired or clock mismatch"))
                            ViewThatFits(in: .horizontal) {
                                HStack { title.fixedSize(); Spacer(); detail.fixedSize() }
                                VStack(alignment: .leading, spacing: 3) { title; detail }
                            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(.bottom, 12)
                }
            } else {
                ContentUnavailableView(Words.t("No reports"), systemImage: "desktopcomputer")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, compact ? 5 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.045, green: 0.069, blue: 0.10))
        .fontDesign(.rounded)
        .environment(\.colorScheme, .dark)
    }

    private func activityText(_ mac: RemoteStatus) -> String {
        guard let a = mac.reportedActivity else { return Words.t("Activity unavailable") }
        var parts = [String]()
        if !a.uncertain || a.waiting > 0 { parts.append(Words.t("%d waiting", a.waiting)) }
        if !a.uncertain || a.working > 0 { parts.append(Words.t("%d working", a.working)) }
        if a.uncertain { parts.append(Words.t("Partial activity")) }
        return parts.joined(separator: " · ")
    }

    private func usageText(_ mac: RemoteStatus) -> String {
        if let tokens = mac.currentTokens(at: now) {
            let value = tokens.today > 0 ? tokens.today.formatted(.number.locale(Words.locale)) : Words.t("No usage recorded")
            return tokens.dayStart == nil ? value + " · " + Words.t("Usage unverified") : value
        }
        switch mac.currentUsageGap(at: now) {
        case .incomplete: return Words.t("Incomplete usage data")
        case .noRecords: return Words.t("No usage recorded")
        case .scanning: return Words.t("Scan in progress")
        case .unverified: return Words.t("Usage unverified")
        case nil: return Words.t("Not in report")
        }
    }

    private func fact(_ title: String, value: String) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout())
        return layout {
            Text(title).foregroundStyle(.secondary)
            if !compact { Spacer() }
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }.font(.dash(compact ? 13 : 15, .medium)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func percent(_ value: Double?) -> String {
        value.map { $0.formatted(.percent.precision(.fractionLength(0)).locale(Words.locale)) } ?? "—"
    }

    private func metrics(_ s: WidgetFeed.System) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { charts(s) }
            VStack { charts(s) }
        }
    }

    @ViewBuilder private func charts(_ s: WidgetFeed.System) -> some View {
        metric(Words.t("CPU"), s.cpu, s.cpuHistory, ReportSignal.load(s.cpu).tint)
        metric(Words.t("Memory"), s.reportedMemory, s.memoryHistory, s.memorySignal.tint)
    }

    private func metric(_ title: String, _ value: Double?, _ samples: [Double?], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let top = compact ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            top {
                Text(title).font(.headline)
                if compact { Spacer() }
                Text(percent(value)).font(.dash(compact ? 23 : 32)).monospacedDigit().foregroundStyle(color)
            }
            if samples.compactMap({ $0 }).count > 1 {
                GeometryReader { g in
                    Path { path in
                        var join = false
                        for (i, sample) in samples.enumerated() {
                            guard let sample else { join = false; continue }
                            let p = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(samples.count - 1),
                                            y: g.size.height * (1 - min(1, max(0, sample))))
                            if join { path.addLine(to: p) } else { path.move(to: p) }
                            join = true
                        }
                    }.stroke(color, lineWidth: 2)
                }.frame(height: compact ? 28 : 42).accessibilityHidden(true)
                Text(Words.t("10-minute history")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 176, maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 9 : 15).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Both editors send field changes to the live settings store, never a captured copy of the form.
struct ReportBoardControls: View {
    let settings: PhoneSettings
    let macs: [RemoteStatus]
    let change: (@escaping (inout PhoneSettings) -> Void) -> Void

    @StateObject private var edits = Edits()

    private final class Edits: ObservableObject {
        @Published var history = ReportHistory()
    }

    private func applyEdit(_ action: @escaping (inout PhoneSettings) -> Void) {
        change { edits.history.record(&$0, edit: action) }
    }

    private func field<T>(_ path: WritableKeyPath<PhoneSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: path] }, set: { value in applyEdit { $0[keyPath: path] = value } })
    }

    var body: some View {
        Section(Words.t("My board")) {
            Toggle(Words.t("Show board first"), isOn: field(\.boardEnabled))
            Picker(Words.t("Source Mac"), selection: field(\.boardSource)) {
                Text(Words.t("Automatic")).tag("")
                ForEach(macs.filter { !settings.hidden.contains($0.id) }) { mac in
                    Text(mac.name).tag(mac.id)
                }
                if !settings.boardSource.isEmpty,
                   !macs.contains(where: { $0.id == settings.boardSource && !settings.hidden.contains($0.id) }) {
                    Text(Words.t("Source unavailable")).tag(settings.boardSource)
                }
            }
            Picker(Words.t("Portrait columns"), selection: field(\.portraitColumns)) {
                ForEach(1...2, id: \.self) { Text(String($0)).tag($0) }
            }
            Picker(Words.t("Landscape columns"), selection: field(\.landscapeColumns)) {
                ForEach(1...3, id: \.self) { Text(String($0)).tag($0) }
            }
        }

        Section {
            HStack {
                Button(Words.t("Undo board edit")) { change { edits.history.step(&$0, redo: false) } }
                    .disabled(!edits.history.available(settings, redo: false))
                Spacer()
                Button(Words.t("Redo board edit")) { change { edits.history.step(&$0, redo: true) } }
                    .disabled(!edits.history.available(settings, redo: true))
            }.buttonStyle(.borderless)
            Text(Words.t("Card alerts")).font(.headline)
            Menu(Words.t("Replace cards")) {
                ForEach(BoardPreset.allCases.filter { $0 != .finance }, id: \.self) { value in
                    Button(value == .tracking ? Words.t("Blank board") : value.title) {
                        applyEdit { $0.boardCards = ReportCard.template(value) }
                    }
                }
                Button(Words.t("Restore default cards")) { applyEdit { $0.boardCards = ReportCard.standard } }
            }
            ForEach(settings.boardCards, id: \.self) { card in
                HStack {
                    Text(card.title)
                    Spacer()
                    if !card.thresholds.isEmpty {
                        Picker(Words.t("Alert threshold for %@", card.title), selection: field(\.[limit: card])) {
                            Text(Words.t("Off")).tag(0)
                            ForEach(card.thresholds, id: \.self) { limit in
                                Text(card.thresholdText(limit)).tag(limit)
                            }
                        }.labelsHidden().fixedSize()
                            .accessibilityLabel(Words.t("Alert threshold for %@", card.title))
                    }
                    Menu {
                        Toggle(Words.t("Full width"), isOn: field(\.[fullWidth: card]))
                        if !card.thresholds.isEmpty {
                            Toggle(Words.t("Hide when within limits"), isOn: field(\.[conditional: card]))
                                .disabled(settings[limit: card] == 0)
                        }
                        Divider()
                        Button(Words.t("Move up")) { move(card, -1) }.disabled(settings.boardCards.first == card)
                        Button(Words.t("Move down")) { move(card, 1) }.disabled(settings.boardCards.last == card)
                        Button(Words.t("Remove"), role: .destructive) {
                            applyEdit { $0.boardCards.removeAll { $0 == card } }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(minWidth: 32, minHeight: 30)
                    }.fixedSize().accessibilityLabel(Words.t("Edit %@", card.title))
                }
            }
            Menu(Words.t("Add card")) {
                ForEach(ReportCard.allCases.filter { !settings.boardCards.contains($0) }, id: \.self) { card in
                    Button(card.title) {
                        applyEdit { if !$0.boardCards.contains(card) { $0.boardCards.append(card) } }
                    }
                }
            }.disabled(settings.boardCards.count == ReportCard.allCases.count)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(Words.t("An empty board is skipped. Automatic selects a Mac with a recent report when possible."))
                Text(Words.t("While the board is enabled and the app is open, a new threshold crossing highlights the card. Battery alerts use the lower limit."))
            }
        }
    }

    private func move(_ card: ReportCard, _ offset: Int) {
        applyEdit { s in
            guard let index = s.boardCards.firstIndex(of: card),
                  s.boardCards.indices.contains(index + offset) else { return }
            s.boardCards.swapAt(index, index + offset)
        }
    }
}
