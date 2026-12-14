import Foundation

// Meters: one model for every kind of limit the limits page shows (docs/widgets-plan.md, "Design decisions" 1 and 2;
// the file protocol is docs/meters.md). A meter is one number someone watches run down or fill up: a plan's window
// that resets, a prepaid balance, a budget for a period. Claude's and Codex's limits become meters in code
// (`Meter.adapt`); anything else arrives as a file in ~/.local/state/deskdash/meters/ (`MeterFile.parse`).
//
// This file is compiled into the package and into the widget extension and its host app, so it uses Foundation only,
// and holds no words of either language: notes come out as `Meter.Note`, which each side words itself.

struct Meter: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        /// A share used of a period that resets: `value` is the percent USED (0-100).
        case window
        /// An amount left that only goes down until topped up: `value` is what is LEFT, `limit` what it started from.
        case balance
        /// An amount spent against a ceiling for a period: `value` is what is SPENT, `limit` the budget.
        case budget
    }

    /// Stable and unique; a file's name by default.
    var id: String
    /// The header: meters of one group share it, and the first one's name is the group's.
    var name: String
    /// Beside the figure: "LEFT WEEK", "Credits", "This month".
    var label: String?
    var kind: Kind
    var value: Double
    var limit: Double?
    /// "%", a currency code ("USD"), or a word ("credits", "requests"); for display only.
    var unit: String?
    var resetsAt: Date?
    /// The period's length, with `resetsAt`: gives the even pace and the "runs out" estimate, and the next reset.
    var windowSeconds: Double?
    /// When the source reported it.
    var updatedAt: Date?
    /// Meters of one group share a header (Claude's week and its Fable week).
    var group: String?
    var plan: String?
    /// Amber and red below these amounts LEFT, in the meter's own unit, in place of the shares 20% and 10%: percent
    /// left for a window, the amount left for a balance, the budget less what is spent for a budget.
    var warnBelow: Double?
    var critBelow: Double?
    /// Where it came from, set by the feeder: the file's name in meters/ ("openrouter.json"); nil for the built-in
    /// ones. Never read from a meter file itself.
    var source: String? = nil
    /// Populated by the receiving device for display only.
    var reportedBy: String? = nil
    /// Only the comparison result travels with a shared built-in meter.
    var planBelowAlert: Bool? = nil

    /// What a group goes by: its `group`, else the meter's own id.
    var groupKey: String { group ?? id }

    /// Keep the original identifiers for account 1 so existing preferences and clients still match.
    /// Encode the slot in both keys so older readers also keep the allowances separate.
    func forAccount(_ number: Int) -> Meter {
        guard number > 1 else { return self }
        var copy = self
        copy.id = "\(id)#\(number)"
        copy.group = "\(groupKey)#\(number)"
        copy.name = "\(name) · #\(number)"
        return copy
    }
}

// MARK: reading one at a time

extension Meter {
    /// How full it looks, worst last.
    enum Level: Int, Comparable, Sendable {
        case ok, low, runningOut, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// The line under the bar; each side words it (Words.note in the widget, `text` for the command line).
    enum Note: Equatable, Sendable {
        /// The last reported window has expired. Usage for the new one is unknown.
        case rolled
        /// At the pace so far it runs out then, before the reset.
        case runsOut(Date)
        case resets(Date)
        /// Nothing else to say, and the report is old: when it was made.
        case reported(Date)
    }

    /// The meter as of a moment: the shares the page draws, the color, and the note.
    struct Reading: Equatable, Sendable {
        /// Keep the source values and time intact, even after the window ends.
        var meter: Meter
        /// The share left, 0...1; nil when it cannot be known (a balance or budget without a limit).
        var left: Double?
        /// The share an even pace would leave by now, 0...1: the bar's white tick. Only with a known period.
        var pace: Double?
        var runsOut: Date?
        var rolled: Bool
        var level: Level
        var note: Note?

        /// For "the tightest first": the share left, or where its level puts it when there is no share.
        var tightness: Double {
            if let left { return left }
            switch level {
            case .critical: return 0
            case .low, .runningOut: return 0.15
            case .ok: return 1
            }
        }

        /// What is left in the meter's own terms: percent for a window, the amount for a balance or budget.
        var amountLeft: Double? {
            guard !rolled else { return nil }
            return switch meter.kind {
            case .window: max(0, 100 - meter.value)
            case .balance: meter.value
            case .budget: meter.limit.map { $0 - meter.value }
            }
        }
    }

    /// A report older than this, with nothing else to say, is noted with its age.
    static let staleAfter: TimeInterval = 6 * 3600
    /// A "runs out" estimate only from a report younger than this. Claude and Codex report only as they are used, so
    /// a quiet hour most likely means nothing was used since, and the pace before it no longer holds; a script on a
    /// timer that stopped writing says nothing about the pace either. Older reports note when the period resets.
    static let estimateFor: TimeInterval = 3600

    /// Project from the sample time. Redrawing an unchanged sample must not move its estimate.
    static func exhaustion(used: Double?, period: TimeInterval?, resets: Date?, reported: Date?, now: Date) -> Date? {
        guard let used, used > 0, used < 1, let period, period > 0, let resets, resets > now,
              let reported, reported <= now + 120, now.timeIntervalSince(reported) <= estimateFor else { return nil }
        let sample = min(now, reported)
        let elapsed = 1 - resets.timeIntervalSince(sample) / period
        guard elapsed > 0.02 else { return nil }
        let out = sample + (1 - used) / (used / (elapsed * period))
        return out > now && out < resets ? out : nil
    }

    static func windowLabel(_ seconds: TimeInterval) -> String {
        if seconds == 18000 { return Words.t("LEFT 5H") }
        if seconds == 604800 { return Words.t("LEFT WEEK") }
        guard seconds.isFinite, seconds >= 60, seconds <= 366 * 86400 else { return Words.t("Remaining") }
        return Words.t("Left · %d min", Int(seconds / 60))
    }

    func reading(at now: Date) -> Reading {
        if let resetsAt, now >= resetsAt {
            return Reading(meter: self, left: nil, pace: nil, runsOut: nil, rolled: true, level: .ok, note: .rolled)
        }
        let m = self
        let period = (windowSeconds ?? 0) > 0 ? windowSeconds : nil

        // The share used, 0...1, where there is one.
        let used: Double? = switch kind {
        case .window: min(1, max(0, m.value / 100))
        case .budget: m.limit.flatMap { $0 > 0 ? min(1, max(0, m.value / $0)) : nil }
        case .balance: m.limit.flatMap { $0 > 0 ? min(1, max(0, 1 - m.value / $0)) : nil }
        }
        let left = used.map { 1 - $0 }

        // The even pace, for a known period that is under way.
        var elapsed: Double?
        if let resets = m.resetsAt, let period, used != nil {
            elapsed = min(1, max(0, 1 - resets.timeIntervalSince(now) / period))
        }
        let runsOut = Self.exhaustion(used: used, period: period, resets: resetsAt, reported: updatedAt, now: now)

        var r = Reading(meter: m, left: left, pace: elapsed.map { 1 - $0 }, runsOut: runsOut, rolled: false,
                        level: .ok, note: nil)
        let amount = r.amountLeft
        func below(_ threshold: Double?, share: Double) -> Bool {
            if let threshold, let amount { return amount < threshold }
            return left.map { $0 < share - 1e-9 } ?? false  // 90 of 100 used leaves 10%: not under 10%
        }
        let empty = kind == .balance && m.value <= 0
        if empty || below(critBelow, share: 0.10) {
            r.level = .critical
        } else if runsOut != nil {
            r.level = .runningOut
        } else if below(warnBelow, share: 0.20) {
            r.level = .low
        }

        if let runsOut {
            r.note = .runsOut(runsOut)
        } else if let resets = m.resetsAt {
            r.note = .resets(resets)
        } else if let updated = updatedAt, now.timeIntervalSince(updated) > Self.staleAfter {
            r.note = .reported(updated)
        }
        return r
    }
}

// MARK: figures

extension Meter {
    /// The big figure: what is left of a window ("46%"), a balance's amount ("$12.40"), a budget's spend ("$31.20").
    func figure(_ reading: Reading) -> String {
        guard !reading.rolled else { return "—" }
        return switch kind {
        case .window: "\(Int(((reading.left ?? 0) * 100).rounded()))%"
        case .balance, .budget: Self.amount(reading.meter.value, unit: unit)
        }
    }

    /// A budget's ceiling, to go beside its spend; nil for the other kinds.
    var ofLimit: String? {
        guard kind == .budget, let limit else { return nil }
        // A currency keeps its symbol ("/ $100"); a word is said once, by the figure ("2.4M tokens / 10M").
        return Self.amount(limit, unit: Self.isCurrency(unit) ? unit : nil)
    }

    static func isCurrency(_ unit: String?) -> Bool {
        guard let unit = unit?.trimmingCharacters(in: .whitespaces) else { return false }
        return unit.count == 3 && unit == unit.uppercased() && unit.allSatisfy(\.isLetter)
    }

    private static let symbols: [String: String] = [
        "USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "CNY": "¥", "TWD": "NT$", "HKD": "HK$", "KRW": "₩",
        "AUD": "A$", "CAD": "C$", "SGD": "S$", "INR": "₹",
    ]

    /// An amount in its unit, short enough for a widget: "$12.40", "$1,250", "1,250 credits", "2.4M tokens", "37%".
    /// Cents under 100 of a currency; whole numbers with grouping above; a million and up as "M".
    static func amount(_ x: Double, unit: String?) -> String {
        let unit = unit?.trimmingCharacters(in: .whitespaces) ?? ""
        let currency = isCurrency(unit)
        let magnitude = abs(x)
        let digits: String
        if magnitude >= 1_000_000 {
            digits = compact(magnitude / 1_000_000) + "M"
        } else if currency {
            digits = grouped(magnitude, decimals: magnitude < 100 && magnitude.rounded() != magnitude ? 2 : 0)
        } else {
            let whole = magnitude.rounded() == magnitude || magnitude >= 100
            digits = grouped(magnitude, decimals: whole ? 0 : (magnitude < 10 ? 2 : 1))
        }
        let sign = x < 0 && digits.contains(where: { $0 != "0" && $0 != "." && $0 != "," }) ? "-" : ""
        if unit.isEmpty { return sign + digits }
        if unit == "%" { return sign + digits + "%" }
        if currency, let symbol = symbols[unit] { return sign + symbol + digits }
        return sign + digits + " " + unit
    }

    private static func grouped(_ x: Double, decimals: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.roundingMode = .halfUp
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.groupingSize = 3
        f.minimumFractionDigits = decimals
        f.maximumFractionDigits = decimals
        return f.string(from: NSNumber(value: x)) ?? String(x)
    }

    /// Millions: "2.4", "1.25", "12.5", "250", without trailing zeros.
    private static func compact(_ x: Double) -> String {
        var t = abs(x) >= 100 ? grouped(x, decimals: 0) : grouped(x, decimals: abs(x) >= 10 ? 1 : 2)
        if t.contains(".") {
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
        }
        return t
    }
}

// MARK: groups

extension Meter {
    /// Meters by group, in the order each group first appears; within a group, in the order given.
    static func groups(_ meters: [Meter]) -> [[Meter]] {
        var order: [String] = []
        var by: [String: [Meter]] = [:]
        for m in meters {
            if by[m.groupKey] == nil { order.append(m.groupKey) }
            by[m.groupKey, default: []].append(m)
        }
        return order.compactMap { by[$0] }
    }
}

// MARK: Claude and Codex

extension Meter {
    /// One model's weekly window beside the plan's (Claude's Fable or Opus), from `weekly_models` in Claude's file.
    struct ModelWindow: Equatable, Sendable {
        var name: String
        var window: WidgetFeed.Limits.Window
    }

    /// An agent's plan limits as meters: group `claude` or `chatgpt` (Codex runs on a ChatGPT plan), a meter per
    /// window (5 hours, week, each model's week). Labels in the feed's language (`Words.language`), as the limits page
    /// always had them.
    static func adapt(_ limits: WidgetFeed.Limits, models: [ModelWindow] = []) -> [Meter] {
        let codex = limits.kind == "codex"
        let group = codex ? "chatgpt" : limits.kind
        let name = codex ? "ChatGPT · Codex" : limits.kind.prefix(1).uppercased() + limits.kind.dropFirst()
        func meter(_ id: String, _ label: String, _ w: WidgetFeed.Limits.Window) -> Meter {
            Meter(id: "\(group)-\(id)", name: name, label: label, kind: .window, value: w.used, limit: nil,
                  unit: "%", resetsAt: w.resetsAt, windowSeconds: w.length > 0 ? w.length : nil,
                  updatedAt: limits.updated, group: group, plan: limits.plan)
        }
        var out: [Meter] = []
        if let w = limits.session { out.append(meter("5h", windowLabel(w.length), w)) }
        if let w = limits.week { out.append(meter("week", windowLabel(w.length), w)) }
        for m in models {
            let slug = m.name.lowercased().filter { $0.isLetter || $0.isNumber }
            // The model's name twice: in capitals for a language that writes the label in capitals ("FABLE WEEK"), as it is
            // for one that does not ("Fable 本週剩餘").
            out.append(meter("week-\(slug)", Words.t("[limits] %1$@ WEEK", m.name.uppercased(), m.name), m.window))
        }
        return out
    }

    /// `weekly_models` in Claude's limits file (hooks/claude-usage.sh writes them from the desktop app's usage card).
    static func claudeModels(_ root: [String: Any]) -> [ModelWindow] {
        guard let list = root["weekly_models"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard let name = (m["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                  let used = MeterFile.percentage(m["used_percentage"]) else { return nil }
            return ModelWindow(name: name, window: .init(used: used, resetsAt: MeterFile.date(m["resets_at"]),
                                                         length: 7 * 86400))
        }
    }

    /// Claude's limits file as it stands (hooks/claude-statusline.sh or hooks/claude-usage.sh), for the widget when
    /// no feeder runs: the plan's windows and each model's week.
    static func claudeFile(_ data: Data) -> (limits: WidgetFeed.Limits, models: [ModelWindow])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rate = root["rate_limits"] as? [String: Any] else { return nil }
        func window(_ key: String, _ length: TimeInterval) -> WidgetFeed.Limits.Window? {
            guard let w = rate[key] as? [String: Any], let used = MeterFile.percentage(w["used_percentage"]) else { return nil }
            return .init(used: used, resetsAt: MeterFile.date(w["resets_at"]), length: length)
        }
        let session = window("five_hour", 5 * 3600)
        let week = window("seven_day", 7 * 86400)
        guard session != nil || week != nil else { return nil }
        guard let updated = MeterFile.date(root["updatedAt"]) else { return nil }
        return (.init(kind: "claude", plan: root["plan"] as? String, session: session, week: week, updated: updated),
                claudeModels(root))
    }
}

// MARK: the file protocol

/// One file in ~/.local/state/deskdash/meters/: a meter object or an array of them (docs/meters.md). Lenient where it
/// costs nothing (numbers as strings, dates as ISO 8601 or epoch seconds or milliseconds, a kind in any case), strict
/// where a guess would mislead (no kind or no value: that meter is left out). Every problem is named, never thrown.
enum MeterFile {
    /// Bigger files are not read: a meter file is a few hundred bytes.
    static let maxBytes = 64 * 1024
    static let maxMeters = 50
    static let maxText = 60
    static let folder = "/.local/state/deskdash/meters"

    struct Result: Equatable {
        var meters: [Meter] = []
        var problems: [String] = []
    }

    /// `name` is the file's name without ".json": the id of a meter that gives none (with "-2", "-3"... after the
    /// first in an array). `modified` stands in for a missing `updatedAt`.
    static func parse(_ data: Data, name: String, modified: Date? = nil) -> Result {
        var result = Result()
        guard data.count <= maxBytes else {
            result.problems.append("larger than \(maxBytes / 1024) KB: not read")
            return result
        }
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            result.problems.append("not valid JSON")
            return result
        }
        let objects: [Any]
        if let one = json as? [String: Any] {
            objects = [one]
        } else if let list = json as? [Any] {
            objects = list
        } else {
            result.problems.append("not a meter object or an array of them")
            return result
        }
        if objects.count > maxMeters { result.problems.append("more than \(maxMeters) meters: the rest left out") }
        for (i, item) in objects.prefix(maxMeters).enumerated() {
            let at = objects.count > 1 ? "meter \(i + 1): " : ""
            guard let o = item as? [String: Any] else {
                result.problems.append(at + "not an object")
                continue
            }
            var problems: [String] = []
            if let m = meter(o, id: i == 0 ? name : "\(name)-\(i + 1)", modified: modified, problems: &problems) {
                result.meters.append(m)
            }
            result.problems += problems.map { at + $0 }
        }
        return result
    }

    private static func meter(_ o: [String: Any], id fallbackID: String, modified: Date?, problems: inout [String]) -> Meter? {
        guard let kindText = o["kind"] as? String else {
            problems.append("no \"kind\" (window, balance or budget): left out")
            return nil
        }
        guard let kind = Meter.Kind(rawValue: kindText.trimmingCharacters(in: .whitespaces).lowercased()) else {
            problems.append("kind \"\(String(kindText.prefix(maxText)))\" is not window, balance or budget: left out")
            return nil
        }
        guard o["value"] != nil else {
            problems.append("no \"value\": left out")
            return nil
        }
        guard let value = number(o["value"]) else {
            problems.append("\"value\" is not a number: left out")
            return nil
        }
        func text(_ key: String) -> String? {
            guard let raw = o[key], !(raw is NSNull) else { return nil }
            guard let s = raw as? String else {
                problems.append("\"\(key)\" is not text: ignored")
                return nil
            }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : String(t.prefix(maxText))
        }
        func optionalNumber(_ key: String, positive: Bool = false) -> Double? {
            guard let raw = o[key], !(raw is NSNull) else { return nil }
            guard let n = number(raw), !positive || n > 0 else {
                problems.append("\"\(key)\" is not \(positive ? "a positive number" : "a number"): ignored")
                return nil
            }
            return n
        }
        func optionalDate(_ key: String) -> Date? {
            guard let raw = o[key], !(raw is NSNull) else { return nil }
            guard let d = date(raw) else {
                problems.append("\"\(key)\" is not a date (ISO 8601, or epoch seconds or milliseconds): ignored")
                return nil
            }
            return d
        }
        var account = 1
        if let raw = o["account"] {
            guard let slot = number(raw), (1...99).contains(slot), slot.rounded() == slot else {
                problems.append("account must be an integer from 1 to 99: left out")
                return nil
            }
            account = Int(slot)
        }
        let id = text("id") ?? fallbackID
        let resetsAt = optionalDate("resetsAt")
        let windowSeconds = optionalNumber("windowSeconds", positive: true)
        return Meter(id: id, name: text("name") ?? id, label: text("label"), kind: kind, value: value,
                     limit: optionalNumber("limit", positive: true),
                     unit: text("unit") ?? (kind == .window ? "%" : nil), resetsAt: resetsAt, windowSeconds: windowSeconds,
                     updatedAt: optionalDate("updatedAt") ?? modified, group: text("group"), plan: text("plan"),
                     warnBelow: optionalNumber("warnBelow"), critBelow: optionalNumber("critBelow")).forAccount(account)
    }

    // MARK: values

    static func percentage(_ value: Any?) -> Double? {
        guard let n = number(value), (0...100).contains(n) else { return nil }
        return n
    }

    /// A finite number, or a string holding one; never a boolean.
    static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber:
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        case let s as String:
            guard let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite else { return nil }
            return d
        default: return nil
        }
    }

    /// Epoch seconds or milliseconds (a number or a string of one), or ISO 8601 with or without fractional seconds.
    static func date(_ value: Any?) -> Date? {
        if let n = number(value) { return Date(timeIntervalSince1970: abs(n) > 1e11 ? n / 1000 : n) }
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: s)
    }
}

/// The feed's meters, read leniently: one a newer feeder wrote that this build cannot read (a kind it does not know)
/// is skipped, rather than losing the whole feed.
struct MeterList: Codable, Equatable, Sendable {
    var all: [Meter]

    init(_ all: [Meter]) { self.all = all }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [Meter] = []
        while !c.isAtEnd {
            if let m = try? c.decode(Meter.self) {
                out.append(m)
            } else {
                _ = try? c.decode(Skip.self)
            }
        }
        all = out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(all)
    }

    /// Consumes one element of any shape, so the list moves past it.
    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

// MARK: the owner's choices

/// What deskdash Widgets.app's Meters tab sets, kept beside `pages.json` as `meters.json` and honored by every widget
/// that draws meters (the limits page and the clock page's glance): meters and groups hidden, groups and meters put in
/// order, names given, and which meter of a group the small sizes show. The feed always carries every meter; these
/// choices are applied as the widgets draw, so the app can list what is hidden.
struct MeterPrefs: Codable, Equatable, Sendable {
    static let fileName = "meters.json"
    /// Where it is read and written: beside the feed. The snapshot tool and tests point it elsewhere.
    nonisolated(unsafe) static var directory: URL = WidgetFeed.directory

    /// Meters left out, by id.
    var hidden: [String] = []
    /// Groups left out, by group key (`claude`, `chatgpt`, a file meter's group or id).
    var hiddenGroups: [String] = []
    /// Groups in this order; a group not named here follows them, as the default rule places it. Empty: the default
    /// rule (the first group leads, the others follow tightest first).
    var groupOrder: [String] = []
    /// Each group's meters in this order, by group key; a meter not named follows in the feed's order.
    var order: [String: [String]] = [:]
    /// Headers in place of a group's name, by group key.
    var groupNames: [String: String] = [:]
    /// Titles in place of a meter's label, by meter id.
    var labels: [String: String] = [:]
    /// The meter the small sizes show for a group (the small widget's big figure, a card, the clock's glance), by
    /// group key. A group not named here, or whose meter is gone, shows its tightest.
    var prefer: [String: String] = [:]

    var isEmpty: Bool { self == MeterPrefs() }

    init(hidden: [String] = [], hiddenGroups: [String] = [], groupOrder: [String] = [], order: [String: [String]] = [:],
         groupNames: [String: String] = [:], labels: [String: String] = [:], prefer: [String: String] = [:]) {
        (self.hidden, self.hiddenGroups, self.groupOrder, self.order) = (hidden, hiddenGroups, groupOrder, order)
        (self.groupNames, self.labels, self.prefer) = (groupNames, labels, prefer)
    }

    // A field missing (written by hand, or by a build from before it) reads as nothing set, not as an unreadable file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
        hiddenGroups = try c.decodeIfPresent([String].self, forKey: .hiddenGroups) ?? []
        groupOrder = try c.decodeIfPresent([String].self, forKey: .groupOrder) ?? []
        order = try c.decodeIfPresent([String: [String]].self, forKey: .order) ?? [:]
        groupNames = try c.decodeIfPresent([String: String].self, forKey: .groupNames) ?? [:]
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        prefer = try c.decodeIfPresent([String: String].self, forKey: .prefer) ?? [:]
    }

    static var url: URL { directory.appendingPathComponent(fileName) }

    /// The file's, or none set when there is no file or it cannot be read.
    static func read() -> MeterPrefs {
        guard let data = try? Data(contentsOf: url), let prefs = try? JSONDecoder().decode(MeterPrefs.self, from: data)
        else { return MeterPrefs() }
        return prefs
    }

    func write() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url, options: .atomic)
    }

    /// Every group in the order the widgets show them, hidden ones included, each with its meters in order (hidden
    /// ones included) and renamed. What the Meters tab lists.
    func arranged(_ meters: [Meter], at now: Date) -> [[Meter]] {
        let groups = Meter.groups(meters).map { group -> [Meter] in
            let key = group[0].groupKey
            var out = group
            if let wanted = order[key] {
                // Named ones first in the order named, the rest after in the feed's order.
                let rank = Dictionary(wanted.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                out = group.enumerated().sorted { a, b in
                    (rank[a.element.id] ?? wanted.count + a.offset, a.offset) < (rank[b.element.id] ?? wanted.count + b.offset, b.offset)
                }.map(\.element)
            }
            for i in out.indices {
                if let name = groupNames[key], !name.isEmpty { out[i].name = name }
                if let label = labels[out[i].id], !label.isEmpty { out[i].label = label }
            }
            return out
        }
        guard let first = groups.first else { return [] }
        // The default rule: the first leads, the others tightest first.
        func tightest(_ group: [Meter]) -> Double { group.map { $0.reading(at: now).tightness }.min() ?? 1 }
        let byRule = [first] + groups.dropFirst().map { ($0, tightest($0)) }.enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
        guard !groupOrder.isEmpty else { return byRule }
        let rank = Dictionary(groupOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return byRule.enumerated().sorted { a, b in
            (rank[a.element[0].groupKey] ?? groupOrder.count + a.offset, a.offset)
                < (rank[b.element[0].groupKey] ?? groupOrder.count + b.offset, b.offset)
        }.map(\.element)
    }

    /// What the widgets draw: `arranged` without the hidden meters and groups; a group with none left is left out.
    func shown(_ meters: [Meter], at now: Date) -> [[Meter]] {
        arranged(meters.filter { !hidden.contains($0.id) && !hiddenGroups.contains($0.groupKey) }, at: now)
            .filter { !$0.isEmpty }
    }

    /// The meter the small sizes show for this group: the one chosen, if it is still there, else the tightest.
    func lead(_ readings: [Meter.Reading]) -> Meter.Reading? {
        guard let first = readings.first else { return nil }
        if let id = prefer[first.meter.groupKey], let chosen = readings.first(where: { $0.meter.id == id }) { return chosen }
        return readings.min { $0.tightness < $1.tightness }
    }

    func isShown(_ meter: Meter) -> Bool { !hidden.contains(meter.id) && !hiddenGroups.contains(meter.groupKey) }
}

/// Compare measured values only. A forecast is useful for display but cannot trigger a plan alert.
/// Remember each account through temporary gaps and reject older samples after a reconnect.
struct MeterAlertTracker {
    private struct Observation {
        let sample: Date
        let reset: Date?
        let low: Bool
    }
    private var observations: [String: Observation] = [:]
    private var baseline = false
    private(set) var triggered: Meter?

    private(set) var triggeredIDs: Set<String> = []

    private static func currentSample(_ meter: Meter, at now: Date) -> Date? {
        guard let stamp = meter.updatedAt, stamp <= now + 120, now.timeIntervalSince(stamp) <= Meter.staleAfter,
              meter.resetsAt.map({ $0 > now }) ?? true else { return nil }
        return stamp
    }

    static func isLow(_ meter: Meter, at now: Date) -> Bool {
        currentSample(meter, at: now) != nil && belowThreshold(meter, at: now)
    }

    private static func belowThreshold(_ meter: Meter, at now: Date) -> Bool {
        if let measured = meter.planBelowAlert {
            return measured
        } else if meter.kind == .window && (meter.id.hasPrefix("claude-") || meter.id.hasPrefix("chatgpt-")) {
            // Clients predating planBelowAlert used the default threshold.
            return 100 - meter.value < 20
        } else {
            return meter.reading(at: now).level == .critical
        }
    }

    mutating func observe(_ meters: [Meter], at now: Date) -> Bool {
        observations = observations.filter { now.timeIntervalSince($0.value.sample) <= Meter.staleAfter }
        triggered = nil
        triggeredIDs.removeAll()
        for meter in meters {
            guard let stamp = Self.currentSample(meter, at: now) else { continue }
            let previous = observations[meter.id]
            if let previous, previous.sample >= stamp { continue }
            let low = Self.belowThreshold(meter, at: now)
            let newPeriod = previous?.reset.map { stamp >= $0 } ?? false
            if baseline && low && (previous?.low != true || newPeriod) {
                triggeredIDs.insert(meter.id)
                if triggered == nil || meter.value > (triggered?.value ?? 0) { triggered = meter }
            }
            observations[meter.id] = Observation(sample: stamp, reset: meter.resetsAt, low: low)
        }
        baseline = true
        return triggered != nil
    }
}
