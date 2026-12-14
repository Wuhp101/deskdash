import SwiftUI

struct PhoneBoardEditor: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        Form {
            ReportBoardControls(settings: model.settings, macs: model.snapshot?.macs ?? []) { edit in
                model.change(edit)
            }
            Section(PhoneShared.reader == .pad ? Words.t("This iPad only") : Words.t("This iPhone only")) {
                Picker(Words.t("Portrait columns"), selection: $model.customPortrait) {
                    Text(Words.t("Use shared layout")).tag(0)
                    ForEach(1...2, id: \.self) { Text(String($0)).tag($0) }
                }
                Picker(Words.t("Landscape columns"), selection: $model.customLandscape) {
                    Text(Words.t("Use shared layout")).tag(0)
                    ForEach(1...3, id: \.self) { Text(String($0)).tag($0) }
                }
            }
            if model.pages.contains(.board) {
                Button(Words.t("View my board")) {
                    model.page = model.pages.firstIndex(of: .board) ?? 0
                    model.deferTurn()
                    model.showSettings = false
                }
            }
        }
        .navigationTitle(Words.t("My board"))
    }
}

struct PhoneBoardPage: View {
    @ObservedObject var model: PhoneModel
    let snapshot: PhoneSnapshot
    let wide: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let settings = model.settings
        let now = model.now
        let mac = settings.boardMac(in: snapshot.macs, at: now)
        GeometryReader { box in
            let columns = settings.boardColumns(wide: wide, override: wide ? model.customLandscape : model.customPortrait,
                                                width: box.size.width, accessible: typeSize.isAccessibilitySize)
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 8 : 14) {
                    if let mac {
                        Button { model.inspect(.mac(mac.id)) } label: {
                            HStack {
                                ReportMark(mac, at: now).icon(19)
                                Text(mac.name).lineLimit(2).truncationMode(.middle)
                                Spacer(minLength: 2)
                                Text(mac.offline(at: now) ? Say.stale(mac, at: now) : SettingsView.ago(mac.written, now: now))
                                    .font(.subheadline)
                            }.font(.headline).foregroundStyle(mac.offline(at: now) ? Ink.amber : Ink.mint)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else {
                        Text(Words.t("Source unavailable")).foregroundStyle(Ink.amber)
                    }
                    let rows = settings.cardRows(columns: columns, mac: mac, at: now)
                    if rows.isEmpty && !settings.boardCards.isEmpty {
                        Text(Words.t("All hidden cards are within limits")).foregroundStyle(Ink.muted)
                    }
                    VStack(spacing: 10) {
                        ForEach(rows, id: \.self) { row in
                            HStack(spacing: 10) {
                                ForEach(row, id: \.self) { card in
                                    tile(card, mac: mac, at: now)
                                }
                            }
                        }
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func tile(_ card: ReportCard, mac: RemoteStatus?, at now: Date) -> some View {
        let settings = model.settings
        let result = value(card, mac: mac, at: now)
        let local = card == .clock || card == .date
        let warning = settings.warning(card, mac: mac, at: now)
        return Button {
            if let mac { model.inspect(.mac(mac.id)) }
        } label: {
            VStack(alignment: .leading, spacing: wide ? 4 : 10) {
                Text(card.title).font(.subheadline.weight(.medium))
                    .foregroundStyle(warning ? Ink.amber : Ink.muted)
                if warning {
                    Text(Words.t("Alert · %@", card.thresholdText(settings[limit: card])))
                        .font(.caption.bold()).foregroundStyle(Ink.amber)
                }
                Text(result ?? "—")
                    .font(card == .models || card == .agents || typeSize.isAccessibilitySize ? .headline : .dash(wide ? 22 : 28))
                    .lineLimit(card == .models || typeSize.isAccessibilitySize ? nil : 2)
                    .monospacedDigit().minimumScaleFactor(0.65)
                    .foregroundStyle(result == nil ? Ink.muted : Color.white)
                if let mac, let gauge = gauge(card, mac: mac, at: now) {
                    GeometryReader { area in
                        Capsule().fill(Ink.line).overlay(alignment: .leading) {
                            Capsule().fill(warning ? Ink.amber : gauge.1).frame(width: area.size.width * gauge.0)
                        }
                    }.frame(height: 4).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: wide ? 52 : 76, alignment: .leading)
            .padding(wide ? 10 : 16).plate(warning ? Ink.amber : local ? Ink.sky : Ink.mint)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain).disabled(local || mac == nil)
    }

    private func gauge(_ card: ReportCard, mac: RemoteStatus, at now: Date) -> (Double, Color)? {
        guard let share = card.share(mac, at: now) else { return nil }
        if card == .memory, let system = mac.system { return (share, system.memorySignal.tint) }
        if card == .battery { return (share, share < 0.2 ? Ink.amber : Ink.mint) }
        return (share, ReportSignal.load(share).tint)
    }

    private func value(_ card: ReportCard, mac: RemoteStatus?, at now: Date) -> String? {
        if card == .clock { return now.formatted(.dateTime.hour().minute().locale(Words.locale)) }
        if card == .date { return now.formatted(.dateTime.month().day().weekday().locale(Words.locale)) }
        guard let mac, !mac.offline(at: now) else { return nil }
        let system = mac.system
        switch card {
        case .cpu, .gpu, .memory, .battery, .storage: return card.share(mac, at: now).map(Say.percent)
        case .temperature: return card.measured(mac, at: now).map { String(format: "%.0f °C", $0) }
        case .network:
            guard let down = system?.download, (0...1e15).contains(down) else { return nil }
            return "↓ " + Say.bytes(down) + "/s"
        case .tokens: return mac.currentTokens(at: now).flatMap { $0.today > 0 ? Say.tokens($0.today) : nil }
        case .agents:
            guard let agents = mac.reportedActivity else { return nil }
            return Words.t("%d waiting", agents.waiting) + "\n" + Words.t("%d working", agents.working)
        case .models:
            let values = (mac.models ?? []).filter { $0.current(now) }.prefix(8)
            return values.isEmpty ? nil : values.map { $0.provider.rawValue + " · " + $0.summary }.joined(separator: "\n")
        case .clock, .date: return nil
        }
    }
}
