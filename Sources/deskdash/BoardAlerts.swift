import Foundation

extension ReportCard {
    /// Percent of capacity, Celsius, or tokens today. Zero disables the rule.
    var thresholds: [Int] {
        switch self {
        case .cpu, .gpu, .memory, .storage: [50, 60, 70, 75, 80, 85, 90, 95, 99]
        case .temperature: [50, 60, 70, 75, 80, 85, 90, 95, 100]
        case .battery: [5, 10, 15, 20, 25, 30, 40, 50]
        case .tokens: [10_000, 50_000, 100_000, 500_000, 1_000_000, 5_000_000, 10_000_000, 50_000_000, 100_000_000]
        default: []
        }
    }

    func thresholdText(_ limit: Int) -> String {
        guard thresholds.contains(limit) else { return Words.t("Off") }
        let unit = self == .temperature ? " °C" : self == .tokens ? "" : "%"
        return (self == .battery ? "≤ " : "≥ ") + limit.formatted(.number.locale(Words.locale)) + unit
    }

    func share(_ mac: RemoteStatus, at now: Date) -> Double? {
        guard !mac.offline(at: now) else { return nil }
        let raw: Double?
        switch self {
        case .cpu: raw = mac.system?.cpu
        case .gpu: raw = mac.system?.gpu
        case .memory: raw = mac.system?.reportedMemory
        case .battery: raw = mac.battery?.level
        case .storage:
            guard let disk = mac.system?.volumes.first(where: { $0.isInternal }),
                  disk.total > 0, disk.free >= 0, disk.free <= disk.total else { return nil }
            raw = disk.used
        default: return nil
        }
        guard let raw, (0...1).contains(raw) else { return nil }
        return raw
    }

    func measured(_ mac: RemoteStatus, at now: Date) -> Double? {
        guard !mac.offline(at: now) else { return nil }
        switch self {
        case .temperature:
            guard let value = mac.system?.temperature, (0...150).contains(value) else { return nil }
            return value
        case .tokens:
            guard let tokens = mac.currentTokens(at: now), tokens.dayStart != nil else { return nil }
            return Double(tokens.today)
        default: return share(mac, at: now).map { ($0 * 100).rounded() }
        }
    }

    func exceeds(_ value: Double, limit: Int) -> Bool {
        self == .battery ? value <= Double(limit) : value >= Double(limit)
    }
}

extension PhoneSettings {
    subscript(limit card: ReportCard) -> Int {
        get { boardLimits[card.rawValue] ?? 0 }
        set { boardLimits[card.rawValue] = card.thresholds.contains(newValue) ? newValue : nil }
    }

    func warning(_ card: ReportCard, mac: RemoteStatus?, at now: Date) -> Bool {
        let limit = self[limit: card]
        guard boardEnabled, boardCards.contains(card), limit > 0, let mac,
              let value = card.measured(mac, at: now) else { return false }
        return card.exceeds(value, limit: limit)
    }
}

/// Alerts follow observed transitions on one device. New devices and changed rules establish
/// baselines. Gaps are not recovery, and a repeated or older sample cannot rearm a warning.
struct BoardAlertTracker {
    private struct Observation {
        var limit: Int
        var active: Bool
        var day: Date?
    }

    private var source: String?
    private var latestReport: Date?
    private var previous: [ReportCard: Observation] = [:]

    mutating func observe(_ macs: [RemoteStatus], settings: PhoneSettings, at now: Date) -> [ReportCard] {
        guard settings.boardEnabled else { self = Self(); return [] }
        let enabled = settings.boardCards.filter { settings[limit: $0] > 0 }
        previous = previous.filter { enabled.contains($0.key) && settings[limit: $0.key] == $0.value.limit }
        guard let mac = settings.boardMac(in: macs, at: now) else { return [] }
        guard !mac.offline(at: now) else { return [] }
        let repeated = source == mac.id && latestReport == mac.written
        if source != mac.id {
            previous.removeAll()
            source = mac.id
        } else if let latestReport, mac.written < latestReport {
            return []
        }
        // Even a report without the selected measurements supersedes older
        // snapshots. Retain each card’s last measured state across the gap.
        latestReport = mac.written
        var fired: [ReportCard] = []
        for card in enabled {
            let limit = settings[limit: card]
            let old = previous[card]
            if repeated && old != nil { continue }
            guard let value = card.measured(mac, at: now) else { continue }
            let day = card == .tokens ? mac.tokens?.dayStart : nil
            let exceeded = card.exceeds(value, limit: limit)
            let newDay = old?.day != day
            if let old, exceeded, !old.active || newDay { fired.append(card) }
            // Require three points of recovery for fluctuating gauges. A revised token count
            // within the same day never triggers a second daily alert.
            let retained = old?.active == true && !newDay && (card == .tokens ||
                (card == .battery ? value < Double(limit + 3) : value > Double(limit - 3)))
            previous[card] = Observation(limit: limit, active: exceeded || retained, day: day)
        }
        return fired
    }
}

/// Local routes only. Keep identifiers, never a snapshot, session name or stale value.
/// Opening a reminder resolves the current visible reports again.
struct PhoneAttention: Equatable, Sendable {
    var waiting: Set<String> = []
    var meters: Set<String> = []
    var board: [String: [ReportCard: Int]] = [:]

    var isEmpty: Bool { waiting.isEmpty && meters.isEmpty && board.isEmpty }

    mutating func include(_ newer: Self) {
        waiting.formUnion(newer.waiting)
        meters.formUnion(newer.meters)
        for (id, rules) in newer.board {
            board[id, default: [:]].merge(rules) { _, latest in latest }
        }
    }

    func current(_ visible: [RemoteStatus], meters readings: [Meter], settings: PhoneSettings, at now: Date) -> Self {
        var result = Self()
        if settings.waitingAlerts {
            for mac in visible where waiting.contains(mac.id) && !settings.hidden.contains(mac.id) &&
                !mac.offline(at: now) && (mac.reportedActivity?.waiting ?? 0) > 0 {
                result.waiting.insert(mac.id)
            }
        }
        if settings.planAlerts {
            for meter in readings where meters.contains(meter.id) && MeterAlertTracker.isLow(meter, at: now) {
                result.meters.insert(meter.id)
            }
        }
        if let mac = settings.boardMac(in: visible, at: now), let rules = board[mac.id] {
            for (card, limit) in rules where settings[limit: card] == limit && settings.warning(card, mac: mac, at: now) {
                result.board[mac.id, default: [:]][card] = limit
            }
        }
        return result
    }
}

struct PhoneAttentionTracker {
    private var waits = WaitingTracker()
    private var plans = MeterAlertTracker()
    private var board = BoardAlertTracker()
    private var awaitingBaseline = Set<String>()
    private var hidden = Set<String>()

    mutating func updateVisibility(_ settings: PhoneSettings) {
        let excluded = Set(settings.hidden)
        if hidden != excluded {
            // Changing visibility can swap the provider of a merged plan.
            plans = MeterAlertTracker()
            hidden = excluded
        }
        awaitingBaseline.formUnion(excluded)
    }

    mutating func observe(_ visible: [RemoteStatus], meters: [Meter], settings: PhoneSettings, at now: Date) -> PhoneAttention {
        var result = PhoneAttention()
        updateVisibility(settings)
        let shown = visible.filter { !hidden.contains($0.id) }
        if waits.observe(shown, at: now) && settings.waitingAlerts {
            result.waiting = waits.triggeredIDs.subtracting(awaitingBaseline)
        }
        for mac in shown where !mac.offline(at: now) && mac.reportedActivity?.waiting != nil {
            awaitingBaseline.remove(mac.id)
        }
        if plans.observe(meters, at: now) && settings.planAlerts { result.meters = plans.triggeredIDs }
        let cards = board.observe(visible, settings: settings, at: now)
        if !cards.isEmpty, let mac = settings.boardMac(in: visible, at: now) {
            for card in cards { result.board[mac.id, default: [:]][card] = settings[limit: card] }
        }
        return result
    }
}
