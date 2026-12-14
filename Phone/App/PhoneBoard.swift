import SwiftUI

struct PhoneBoardEditor: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        Form {
            ReportBoardControls(settings: model.settings, macs: model.snapshot?.macs ?? []) { edit in
                model.change(edit)
            }
            Section(Words.t("This iPhone only")) {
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
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                        ForEach(settings.boardCards, id: \.self) { card in
                            let result = value(card, mac: mac, at: now)
                            let local = card == .clock || card == .date
                            Button {
                                if let mac { model.inspect(.mac(mac.id)) }
                            } label: {
                                VStack(alignment: .leading, spacing: wide ? 4 : 10) {
                                    Text(card.title).font(.subheadline.weight(.medium)).foregroundStyle(Ink.muted)
                                    Text(result ?? "—")
                                        .font(card == .models || card == .agents || typeSize.isAccessibilitySize ? .headline : .dash(wide ? 22 : 28))
                                        .lineLimit(card == .models || typeSize.isAccessibilitySize ? nil : 2)
                                        .monospacedDigit().minimumScaleFactor(0.65)
                                        .foregroundStyle(result == nil ? Ink.muted : Color.white)
                                    if let mac, let gauge = gauge(card, mac: mac, at: now) {
                                        GeometryReader { area in
                                            Capsule().fill(Ink.line).overlay(alignment: .leading) {
                                                Capsule().fill(gauge.1).frame(width: area.size.width * gauge.0)
                                            }
                                        }.frame(height: 4).accessibilityHidden(true)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: wide ? 52 : 76, alignment: .leading)
                                .padding(wide ? 10 : 16).plate(local ? Ink.sky : Ink.mint)
                                .accessibilityElement(children: .combine)
                            }
                            .buttonStyle(.plain).disabled(local || mac == nil)
                        }
                    }
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func gauge(_ card: ReportCard, mac: RemoteStatus, at now: Date) -> (Double, Color)? {
        guard !mac.offline(at: now) else { return nil }
        let share: Double?
        switch card {
        case .cpu: share = mac.system?.cpu
        case .gpu: share = mac.system?.gpu
        case .memory: share = mac.system?.reportedMemory
        case .storage: share = mac.system?.volumes.first(where: { $0.isInternal && $0.total > 0 })?.used
        case .battery: share = mac.battery?.level
        default: return nil
        }
        guard let share, (0...1).contains(share) else { return nil }
        if card == .memory, let system = mac.system { return (share, system.memorySignal.tint) }
        if card == .battery { return (share, share < 0.2 ? Ink.amber : Ink.mint) }
        return (share, ReportSignal.load(share).tint)
    }

    private func value(_ card: ReportCard, mac: RemoteStatus?, at now: Date) -> String? {
        if card == .clock { return now.formatted(.dateTime.hour().minute().locale(Words.locale)) }
        if card == .date { return now.formatted(.dateTime.month().day().weekday().locale(Words.locale)) }
        guard let mac, !mac.offline(at: now) else { return nil }
        let system = mac.system
        func percent(_ number: Double?) -> String? {
            guard let number, (0...1).contains(number) else { return nil }
            return Say.percent(number)
        }
        switch card {
        case .cpu: return percent(system?.cpu)
        case .gpu: return percent(system?.gpu)
        case .memory: return percent(system?.reportedMemory)
        case .battery: return percent(mac.battery?.level)
        case .storage: return percent(system?.volumes.first(where: { $0.isInternal && $0.total > 0 })?.used)
        case .temperature: return system?.temperature.map { String(format: "%.0f °C", $0) }
        case .network:
            guard let down = system?.download, (0...1e15).contains(down) else { return nil }
            return "↓ " + Say.bytes(down) + "/s"
        case .tokens: return mac.currentTokens(at: now).map { Say.tokens($0.today) }
        case .agents:
            guard let agents = mac.agents else { return nil }
            return Words.t("%d waiting", agents.waiting) + " · " + Words.t("%d working", agents.working)
        case .models:
            let values = (mac.models ?? []).filter { $0.current(now) }.prefix(8)
            return values.isEmpty ? nil : values.map { $0.provider.rawValue + " · " + $0.summary }.joined(separator: "\n")
        case .clock, .date: return nil
        }
    }
}
