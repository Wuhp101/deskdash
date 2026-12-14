import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for meters (Sources/deskdash/Meter.swift, Meters.swift; docs/meters.md): the file protocol's
// parsing, each kind's share left, color, pace and note, the figures, and Claude and Codex as adapters. Every number
// here is made up.

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600
private let day: TimeInterval = 86400

private func meter(_ kind: Meter.Kind, _ value: Double, limit: Double? = nil, unit: String? = nil, resets: TimeInterval? = nil,
                   period: TimeInterval? = nil, updated: TimeInterval? = nil, warn: Double? = nil, crit: Double? = nil,
                   id: String = "m", group: String? = nil) -> Meter {
    Meter(id: id, name: id, label: nil, kind: kind, value: value, limit: limit, unit: unit,
          resetsAt: resets.map { now + $0 }, windowSeconds: period, updatedAt: updated.map { now + $0 }, group: group,
          plan: nil, warnBelow: warn, critBelow: crit)
}

final class MeterParsingTests: XCTestCase {
    struct Case {
        let name: String
        let json: String
        let count: Int
        /// Each must appear in one of the problems; no problems at all when empty.
        var problems: [String] = []
        var check: ((MeterFile.Result) -> Void)? = nil
    }

    func testFiles() {
        let cases: [Case] = [
            Case(name: "separate account", json: #"{"kind":"balance","value":2,"account":2}"#, count: 1) { r in
                XCTAssertEqual(r.meters[0].id, "file#2")
                XCTAssertEqual(r.meters[0].groupKey, "file#2")
            },
            Case(name: "invalid account", json: #"{"kind":"balance","value":1,"account":0}"#, count: 0, problems: ["account"]),
            Case(name: "fractional account", json: #"{"kind":"balance","value":1,"account":1.2}"#, count: 0, problems: ["account"]),
            Case(name: "one window", json: #"{"name":"Gemini","label":"Requests today","kind":"window","value":37,"resetsAt":"2027-01-15T08:00:00Z","windowSeconds":86400}"#,
                 count: 1) { r in
                let m = r.meters[0]
                XCTAssertEqual(m.id, "file")  // the file's name, when the meter gives no id
                XCTAssertEqual(m.kind, .window)
                XCTAssertEqual(m.value, 37)
                XCTAssertEqual(m.unit, "%")  // a window's unit by default
                XCTAssertEqual(m.resetsAt, ISO8601DateFormatter().date(from: "2027-01-15T08:00:00Z"))
                XCTAssertEqual(m.windowSeconds, 86400)
                XCTAssertEqual(m.updatedAt, now)  // the file's modification time stands in
            },
            Case(name: "numbers as strings, epoch dates", json: #"{"id":"or","name":"OpenRouter","kind":"balance","value":"12.40","limit":" 50 ","resetsAt":"1800003600","updatedAt":1799999000000}"#,
                 count: 1) { r in
                let m = r.meters[0]
                XCTAssertEqual(m.id, "or")
                XCTAssertEqual(m.value, 12.4)
                XCTAssertEqual(m.limit, 50)
                XCTAssertEqual(m.resetsAt, now + hour)  // seconds
                XCTAssertEqual(m.updatedAt, now - 1000)  // milliseconds
            },
            Case(name: "fractional ISO and epoch seconds", json: #"{"kind":"budget","value":1,"limit":2,"resetsAt":"2027-01-15T08:00:00.500Z","updatedAt":1800000000}"#,
                 count: 1) { r in
                XCTAssertEqual(r.meters[0].resetsAt!.timeIntervalSince1970, ISO8601DateFormatter().date(from: "2027-01-15T08:00:00Z")!.timeIntervalSince1970 + 0.5, accuracy: 0.001)
                XCTAssertEqual(r.meters[0].updatedAt, now)
            },
            Case(name: "kind in any case", json: #"{"kind":" Balance ","value":3}"#, count: 1) { r in
                XCTAssertEqual(r.meters[0].kind, .balance)
                XCTAssertNil(r.meters[0].unit)
            },
            Case(name: "array: ids by position, bad ones named", json: #"""
                [{"kind":"balance","value":5,"name":"A"},
                 {"kind":"budget","value":5,"limit":10},
                 {"value":1},
                 {"kind":"gauge","value":1},
                 42,
                 {"kind":"window"},
                 {"kind":"window","value":true}]
                """#, count: 2,
                 problems: ["meter 3: no \"kind\"", "meter 4: kind \"gauge\"", "meter 5: not an object", "meter 6: no \"value\"",
                            "meter 7: \"value\" is not a number"]) { r in
                XCTAssertEqual(r.meters.map(\.id), ["file", "file-2"])
                XCTAssertEqual(r.meters.map(\.name), ["A", "file-2"])
            },
            Case(name: "bad optional fields are dropped, the meter kept", json: #"{"kind":"budget","value":5,"limit":"lots","resetsAt":"next week","windowSeconds":-5,"name":7}"#,
                 count: 1, problems: ["\"limit\"", "\"resetsAt\" is not a date", "\"windowSeconds\"", "\"name\" is not text"]) { r in
                XCTAssertNil(r.meters[0].limit)
                XCTAssertNil(r.meters[0].resetsAt)
                XCTAssertNil(r.meters[0].windowSeconds)
                XCTAssertEqual(r.meters[0].name, "file")
            },
            Case(name: "negative limit", json: #"{"kind":"balance","value":5,"limit":-1}"#, count: 1, problems: ["\"limit\""]),
            Case(name: "nulls are as if absent", json: #"{"kind":"balance","value":5,"limit":null,"unit":null,"resetsAt":null,"label":null}"#, count: 1) { r in
                XCTAssertNil(r.meters[0].limit)
                XCTAssertNil(r.meters[0].label)
            },
            Case(name: "long text cut", json: #"{"kind":"balance","value":1,"name":"\#(String(repeating: "x", count: 200))"}"#, count: 1) { r in
                XCTAssertEqual(r.meters[0].name.count, MeterFile.maxText)
            },
            Case(name: "not JSON", json: "{not json", count: 0, problems: ["not valid JSON"]),
            Case(name: "half written", json: #"{"kind":"balance","val"#, count: 0, problems: ["not valid JSON"]),
            Case(name: "a bare number", json: "42", count: 0, problems: ["not a meter object"]),
            Case(name: "a string", json: #""hello""#, count: 0, problems: ["not a meter object"]),
            Case(name: "an empty array", json: "[]", count: 0),
            Case(name: "too many", json: "[" + Array(repeating: #"{"kind":"balance","value":1}"#, count: 60).joined(separator: ",") + "]",
                 count: MeterFile.maxMeters, problems: ["more than 50"]),
            Case(name: "too big", json: #"{"kind":"balance","value":1,"name":"\#(String(repeating: "x", count: 70_000))"}"#, count: 0,
                 problems: ["larger than 64 KB"]),
            Case(name: "infinite numbers", json: #"{"kind":"balance","value":"inf"}"#, count: 0, problems: ["not a number"]),
        ]
        for c in cases {
            let r = MeterFile.parse(Data(c.json.utf8), name: "file", modified: now)
            XCTAssertEqual(r.meters.count, c.count, c.name)
            if c.problems.isEmpty {
                XCTAssertEqual(r.problems, [], c.name)
            } else {
                for p in c.problems {
                    XCTAssertTrue(r.problems.contains { $0.contains(p) }, "\(c.name): no problem with \"\(p)\" in \(r.problems)")
                }
            }
            if r.meters.count == c.count { c.check?(r) }
        }
    }

    func testDates() {
        let cases: [(Any?, Date?)] = [
            (1_800_000_000, now), (1_800_000_000_000, now), ("1800000000", now), ("1800000000000", now),
            ("2027-01-15T08:00:00Z", now), ("2027-01-15T16:00:00+08:00", now), ("2027-01-15T08:00:00.250Z", now + 0.25),
            ("2027-01-15", nil), ("soon", nil), (true, nil), (nil, nil),
        ]
        for (value, expected) in cases {
            XCTAssertEqual(MeterFile.date(value), expected, "\(String(describing: value))")
        }
    }
}

final class MeterReadingTests: XCTestCase {
    struct Case {
        let name: String
        let meter: Meter
        let left: Double?
        let level: Meter.Level
        var pace: Double? = nil
        var note: Meter.Note? = nil
        var check: ((Meter.Reading) -> Void)? = nil
    }

    func testReadings() {
        let week = 7 * day
        let cases: [Case] = [
            // window: value is the percent used.
            Case(name: "window, on pace", meter: meter(.window, 38, resets: 6120, period: 5 * hour), left: 0.62, level: .ok,
                 pace: 6120 / (5 * hour), note: .resets(now + 6120)),
            Case(name: "window, running out before the reset", meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: 0),
                 left: 0.31, level: .runningOut, pace: 3.3 / 7) { r in
                guard case .runsOut(let d) = r.note else { return XCTFail("note \(String(describing: r.note))") }
                XCTAssertEqual(d.timeIntervalSince(now), 0.31 * (1 - 3.3 / 7) * week / 0.69, accuracy: 1)
            },
            Case(name: "window, low", meter: meter(.window, 85), left: 0.15, level: .low),
            Case(name: "window, 10% left is low, not critical", meter: meter(.window, 90), left: 0.10, level: .low),
            Case(name: "window, under 10% left", meter: meter(.window, 95), left: 0.05, level: .critical),
            Case(name: "window, over 100 used", meter: meter(.window, 130), left: 0, level: .critical),
            Case(name: "window, critBelow in percent left", meter: meter(.window, 75, crit: 30), left: 0.25, level: .critical),
            Case(name: "at reset", meter: meter(.window, 97, resets: 0, period: hour), left: nil, level: .ok, note: .rolled),
            Case(name: "several periods later", meter: meter(.window, 50, resets: -2.5 * hour, period: hour),
                 left: nil, level: .ok, note: .rolled),
            Case(name: "unknown period", meter: meter(.window, 50, resets: -100), left: nil, level: .ok, note: .rolled),
            Case(name: "window, just started: no estimate yet", meter: meter(.window, 10, resets: 0.99 * hour, period: hour),
                 left: 0.9, level: .ok, pace: 0.99, note: .resets(now + 0.99 * hour)),
            Case(name: "window, old report", meter: meter(.window, 20, updated: -12 * day), left: 0.8, level: .ok,
                 note: .reported(now - 12 * day)),
            Case(name: "window, recent report says nothing", meter: meter(.window, 20, updated: -hour), left: 0.8, level: .ok),

            // "Runs out" from an old report (seen: 1% left, reported 5.5 hours ago, still "runs out in 5 min").
            Case(name: "window, runs out, dated from a report 30 min old",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: -0.5 * hour),
                 left: 0.31, level: .runningOut, pace: 3.3 / 7) { r in
                // 69% used by the report, 3.7 days and 30 min into the week: the rest at that pace from the report.
                let elapsed = (1 - 3.3 / 7) * week - 0.5 * hour
                XCTAssertEqual(r.runsOut!.timeIntervalSince(now), -0.5 * hour + 0.31 * elapsed / 0.69, accuracy: 1)
                XCTAssertEqual(r.note, .runsOut(r.runsOut!))
            },
            Case(name: "window, 1% left reported 5.5 h ago: no estimate, when it resets",
                 meter: meter(.window, 99, resets: 2 * day, period: week, updated: -5.5 * hour),
                 left: 0.01, level: .critical, pace: 2.0 / 7, note: .resets(now + 2 * day)) { r in
                XCTAssertNil(r.runsOut)
            },
            Case(name: "window, report just over an hour old: no estimate",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: -hour - 60),
                 left: 0.31, level: .ok, pace: 3.3 / 7, note: .resets(now + 3.3 * day)),
            Case(name: "window, report an hour old still estimates",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: -hour),
                 left: 0.31, level: .runningOut, pace: 3.3 / 7) { r in
                XCTAssertNotNil(r.runsOut)
            },
            Case(name: "window, the estimate passed since the report",
                 meter: meter(.window, 99, resets: 4 * hour, period: 5 * hour, updated: -50 * 60),
                 left: 0.01, level: .critical, pace: 0.8, note: .resets(now + 4 * hour)) { r in
                // 99% in the first 10 min of the window: the last 1% went in 6 s, long before now.
                XCTAssertNil(r.runsOut)
            },
            Case(name: "window, report ahead by ten minutes is unreliable",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: 600),
                 left: 0.31, level: .ok, pace: 3.3 / 7, note: .resets(now + 3.3 * day)),
            Case(name: "window, no report time means no projection",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week),
                 left: 0.31, level: .ok, pace: 3.3 / 7, note: .resets(now + 3.3 * day)),
            Case(name: "window, allow small clock differences",
                 meter: meter(.window, 69, resets: 3.3 * day, period: week, updated: 60),
                 left: 0.31, level: .runningOut, pace: 3.3 / 7) { r in
                XCTAssertNotNil(r.runsOut)
            },
            Case(name: "budget, running out, report 2 h old: no estimate",
                 meter: meter(.budget, 80, limit: 100, resets: 20 * day, period: 30 * day, updated: -2 * hour),
                 left: 0.2, level: .ok, pace: 2.0 / 3, note: .resets(now + 20 * day)),

            // balance: value is what is left.
            Case(name: "balance of a limit", meter: meter(.balance, 12.4, limit: 50, unit: "USD"), left: 0.248, level: .ok),
            Case(name: "balance, low", meter: meter(.balance, 8, limit: 50), left: 0.16, level: .low),
            Case(name: "balance, under 10%", meter: meter(.balance, 4, limit: 50), left: 0.08, level: .critical),
            Case(name: "balance, empty without a limit", meter: meter(.balance, 0), left: nil, level: .critical) { r in
                XCTAssertEqual(r.tightness, 0)
            },
            Case(name: "balance, overdrawn", meter: meter(.balance, -2, limit: 50), left: 0, level: .critical),
            Case(name: "balance without a limit", meter: meter(.balance, 30), left: nil, level: .ok) { r in
                XCTAssertNil(r.pace)
                XCTAssertEqual(r.tightness, 1)
            },
            Case(name: "balance under warnBelow", meter: meter(.balance, 30, warn: 50), left: nil, level: .low) { r in
                XCTAssertEqual(r.tightness, 0.15)
            },
            Case(name: "balance under critBelow", meter: meter(.balance, 30, warn: 50, crit: 40), left: nil, level: .critical),
            Case(name: "balance thresholds win over shares", meter: meter(.balance, 5, limit: 100, warn: 2, crit: 1), left: 0.05, level: .ok),
            Case(name: "balance, old report", meter: meter(.balance, 100, updated: -12 * day), left: nil, level: .ok,
                 note: .reported(now - 12 * day)),
            Case(name: "balance, past scheduled refill", meter: meter(.balance, 20, limit: 100, resets: -day, period: 30 * day),
                 left: nil, level: .ok, note: .rolled) { r in
                XCTAssertEqual(r.meter.value, 20)
            },
            Case(name: "balance, a grant running out", meter: meter(.balance, 20, limit: 100, resets: 20 * day, period: 30 * day, updated: 0),
                 left: 0.2, level: .runningOut, pace: 2.0 / 3) { r in
                guard case .runsOut(let d) = r.note else { return XCTFail("note \(String(describing: r.note))") }
                XCTAssertEqual(d.timeIntervalSince(now), 2.5 * day, accuracy: 1)  // 80 used in 10 days: 20 more in 2.5
            },

            // budget: value is what is spent.
            Case(name: "budget, on pace", meter: meter(.budget, 31.2, limit: 100, resets: 12 * day, period: 30 * day), left: 0.688,
                 level: .ok, pace: 0.4, note: .resets(now + 12 * day)),
            Case(name: "budget, running out", meter: meter(.budget, 80, limit: 100, resets: 20 * day, period: 30 * day, updated: 0), left: 0.2,
                 level: .runningOut, pace: 2.0 / 3) { r in
                XCTAssertEqual(r.runsOut!.timeIntervalSince(now), 0.2 * (10 * day) / 0.8, accuracy: 1)
            },
            Case(name: "budget, over", meter: meter(.budget, 120, limit: 100), left: 0, level: .critical),
            Case(name: "budget without a limit", meter: meter(.budget, 50), left: nil, level: .ok) { r in
                XCTAssertNil(r.amountLeft)
            },
            Case(name: "budget, warnBelow in amount left", meter: meter(.budget, 75, limit: 100, warn: 30), left: 0.25, level: .low) { r in
                XCTAssertEqual(r.amountLeft, 25)
            },
            Case(name: "budget, a new month", meter: meter(.budget, 95, limit: 100, resets: -hour, period: 30 * day), left: nil,
                 level: .ok, note: .rolled) { r in
                XCTAssertEqual(r.meter.value, 95)
            },
        ]
        for c in cases {
            let r = c.meter.reading(at: now)
            if c.note == .rolled {
                XCTAssertTrue(r.rolled)
                XCTAssertNil(r.amountLeft)
                XCTAssertNil(r.runsOut)
                XCTAssertEqual(r.meter.resetsAt, c.meter.resetsAt)
            }
            if let expected = c.left {
                XCTAssertEqual(r.left ?? -1, expected, accuracy: 1e-9, c.name)
            } else {
                XCTAssertNil(r.left, c.name)
            }
            XCTAssertEqual(r.level, c.level, c.name)
            if let pace = c.pace {
                XCTAssertEqual(r.pace ?? -1, pace, accuracy: 1e-6, c.name)
            } else if c.check == nil {
                XCTAssertNil(r.pace, c.name)
            }
            if c.note != nil || c.check == nil { XCTAssertEqual(r.note, c.note, c.name) }
            c.check?(r)
        }
    }

    func testFigures() {
        let amounts: [(Double, String?, String)] = [
            (12.4, "USD", "$12.40"), (19, "USD", "$19"), (1250, "USD", "$1,250"), (184.5, "USD", "$185"),
            (1_250_000, "USD", "$1.25M"), (12.5, "EUR", "€12.50"), (12.4, "CHF", "12.40 CHF"), (-3.5, "USD", "-$3.50"),
            (1250, "credits", "1,250 credits"), (2_400_000, "tokens", "2.4M tokens"), (10_000_000, "tokens", "10M tokens"),
            (37, "%", "37%"), (0.75, nil, "0.75"), (12.25, "requests", "12.3 requests"), (3, nil, "3"), (-0.001, "USD", "$0.00"), (0.5, "USD", "$0.50"),
        ]
        for (x, unit, expected) in amounts {
            XCTAssertEqual(Meter.amount(x, unit: unit), expected, "\(x) \(unit ?? "")")
        }
        let window = meter(.window, 54)
        XCTAssertEqual(window.figure(window.reading(at: now)), "46%")
        XCTAssertNil(window.ofLimit)
        let budget = meter(.budget, 31.2, limit: 100, unit: "USD")
        XCTAssertEqual(budget.figure(budget.reading(at: now)), "$31.20")
        XCTAssertEqual(budget.ofLimit, "$100")
        let tokens = meter(.budget, 2_400_000, limit: 10_000_000, unit: "tokens")
        XCTAssertEqual(tokens.ofLimit, "10M")  // the unit is said once, by the figure
        let balance = meter(.balance, 12.4, limit: 50, unit: "USD")
        XCTAssertEqual(balance.figure(balance.reading(at: now)), "$12.40")
        XCTAssertNil(balance.ofLimit)  // a balance shows what is left, not "of"
        let refilled = meter(.balance, 20, limit: 100, unit: "USD", resets: -day, period: 30 * day)
        XCTAssertEqual(refilled.figure(refilled.reading(at: now)), "—")
    }

    func testGroups() {
        let meters = [meter(.window, 1, id: "claude-5h", group: "claude"), meter(.balance, 1, id: "or"),
                      meter(.window, 1, id: "claude-week", group: "claude"), meter(.budget, 1, id: "api", group: "openai"),
                      meter(.balance, 1, id: "credits", group: "openai")]
        XCTAssertEqual(Meter.groups(meters).map { $0.map(\.id) }, [["claude-5h", "claude-week"], ["or"], ["api", "credits"]])
        XCTAssertEqual(Meter.groups([]).count, 0)
    }
}

final class MeterAdapterTests: XCTestCase {
    func testClaudeFiles() {
        struct Case {
            let name: String
            let json: String
            let ids: [String]
            var labels: [String] = []
            var plan: String? = nil
        }
        let cases = [
            Case(name: "desktop app: week and a model's week",
                 json: #"{"updatedAt":1800000000000,"source":"claude-desktop","plan":"max","rate_limits":{"seven_day":{"used_percentage":54,"resets_at":"2027-01-15T08:00:00.868Z"}},"weekly_models":[{"name":"Fable","used_percentage":76,"resets_at":"2027-01-15T08:00:00.869Z"}]}"#,
                 ids: ["claude-week", "claude-week-fable"], labels: ["LEFT WEEK", "FABLE WEEK"], plan: "max"),
            Case(name: "status line: 5 hours and week, epoch seconds",
                 json: #"{"updatedAt":1800000000000,"rate_limits":{"five_hour":{"used_percentage":"12","resets_at":1800003600},"seven_day":{"used_percentage":30,"resets_at":1800300000}}}"#,
                 ids: ["claude-5h", "claude-week"], labels: ["LEFT 5H", "LEFT WEEK"]),
            Case(name: "a model without a name is left out",
                 json: #"{"updatedAt":1800000000,"rate_limits":{"seven_day":{"used_percentage":5}},"weekly_models":[{"name":"","used_percentage":1},{"name":"Opus 5","used_percentage":"x"},{"name":"Opus 5","used_percentage":2}]}"#,
                 ids: ["claude-week", "claude-week-opus5"], labels: ["LEFT WEEK", "OPUS 5 WEEK"]),
            Case(name: "unknown source time", json: #"{"rate_limits":{"five_hour":{"used_percentage":23}}}"#, ids: []),
            Case(name: "bad usage", json: #"{"updatedAt":1800000000,"rate_limits":{"five_hour":{"used_percentage":true},"seven_day":{"used_percentage":101}}}"#, ids: []),
            Case(name: "no windows", json: #"{"rate_limits":{}}"#, ids: []),
            Case(name: "not limits", json: #"{"hello":1}"#, ids: []),
            Case(name: "not JSON", json: "{", ids: []),
        ]
        for c in cases {
            guard let file = Meter.claudeFile(Data(c.json.utf8)) else {
                XCTAssertEqual(c.ids, [], c.name)
                continue
            }
            WordsTests.speak("en")
            let meters = Meter.adapt(file.limits, models: file.models)
            XCTAssertEqual(meters.map(\.id), c.ids, c.name)
            XCTAssertEqual(meters.map { $0.label ?? "" }, c.labels, c.name)
            XCTAssertTrue(meters.allSatisfy { $0.group == "claude" && $0.name == "Claude" && $0.kind == .window }, c.name)
            XCTAssertEqual(meters.first?.plan, c.plan, c.name)
        }
        let desktop = Meter.claudeFile(Data(cases[0].json.utf8))!
        WordsTests.speak("zh-Hant")
        let m = Meter.adapt(desktop.limits, models: desktop.models)
        XCTAssertEqual(m.map { $0.label ?? "" }, ["本週剩餘", "Fable 本週剩餘"])
        XCTAssertEqual(m[0].value, 54)
        XCTAssertEqual(m[0].windowSeconds, 7 * day)
        XCTAssertEqual(m[0].updatedAt, now)
    }

    func testAgentLimits() {
        let claude = AgentLimits(kind: .claude, plan: "max",
                                 session: UsageWindow(used: 38, resetsAt: now + 6120, length: 5 * hour),
                                 week: UsageWindow(used: 69, resetsAt: now + 3.3 * day, length: 7 * day), updated: now - 40,
                                 models: [.init(name: "Fable", window: .init(used: 80, resetsAt: now + 3.3 * day, length: 7 * day))])
        let codex = AgentLimits(kind: .codex, plan: "plus", session: nil,
                                week: UsageWindow(used: 99, resetsAt: now + day, length: 7 * day), updated: now - 900)
        struct Case { let limits: AgentLimits; let language: String; let ids: [String]; let labels: [String]; let group: String; let name: String }
        let cases = [
            Case(limits: claude, language: "en", ids: ["claude-5h", "claude-week", "claude-week-fable"],
                 labels: ["LEFT 5H", "LEFT WEEK", "FABLE WEEK"], group: "claude", name: "Claude"),
            Case(limits: codex, language: "zh-Hant", ids: ["chatgpt-week"], labels: ["本週剩餘"], group: "chatgpt", name: "ChatGPT · Codex"),
        ]
        for c in cases {
            WordsTests.speak(c.language)
            let meters = c.limits.meters(.init())
            XCTAssertEqual(meters.map(\.id), c.ids)
            XCTAssertEqual(meters.map { $0.label ?? "" }, c.labels)
            XCTAssertTrue(meters.allSatisfy { $0.group == c.group && $0.name == c.name && $0.plan == c.limits.plan })
            XCTAssertTrue(meters.allSatisfy { $0.updatedAt == c.limits.updated })
        }
        // The same reading as the dock screen's page gives the window.
        WordsTests.speak("en")
        var config = Config.Limits()
        config.claudeAccount = 2
        XCTAssertEqual(claude.meters(config).map(\.id), claude.meters(.init()).map { $0.id + "#2" })
        XCTAssertEqual(codex.meters(config), codex.meters(.init()))
        config.codexAccount = 3
        XCTAssertTrue(codex.meters(config).allSatisfy { $0.name.hasSuffix("#3") })
        let week = claude.meters(.init())[1].reading(at: now)
        XCTAssertEqual(week.left! * 100, claude.week!.left, accuracy: 1e-9)
        // The dock's page estimates from now; a meter from the report, 40 s earlier: within a minute of each other.
        XCTAssertEqual(week.runsOut!.timeIntervalSince(claude.at(now).week!.runsOut(now)!), 0, accuracy: 0.001)
        XCTAssertEqual(codex.meters(.init())[0].reading(at: now).level, .critical)
    }

    func testEmptyFeedDoesNotRestoreDisabledSources() {
        var feed = WidgetFeed()
        feed.limits = [.init(kind: "codex", plan: nil, session: .init(used: 40, resetsAt: nil, length: 18000),
                             week: nil, updated: now)]
        XCTAssertEqual(BoardMeter.all(feed, at: now).count, 1)
        feed.meters = MeterList([])
        XCTAssertEqual(BoardMeter.all(feed, at: now), [])
    }

    func testSamePaceAcrossRefreshes() {
        let quota = UsageWindow(used: 72, resetsAt: now + 3 * day, length: 7 * day, sampledAt: now)
        let projection = quota.runsOut(now)
        XCTAssertNotNil(projection)
        XCTAssertEqual(quota.runsOut(now + 600), projection)
        XCTAssertNil(quota.runsOut(now + 3601))
        XCTAssertNil(Meter.exhaustion(used: 0.72, period: 7 * day, resets: now + 3 * day, reported: nil, now: now))
    }

    func testPlanEvidence() {
        func report(_ stamp: String, _ used: String, _ id: String = "codex") -> String {
            #"{"timestamp":\#(stamp),"payload":{"type":"token_count","rate_limits":{"limit_id":"\#(id)","primary":{"used_percent":\#(used),"window_minutes":300}}}}"#
        }
        let original = report("1800000000", "58")
        let cases: [([String], Double?)] = [
            ([original, report("1799999999", "12")], 58),
            ([original, report("1800000121", "99")], 58),
            ([original, report("1800000010", "64")], 64),
            ([report("null", "8")], nil), ([report("1800000000", "98", "other")], nil),
            ([report("1800000000", "true")], nil), ([report("1800000000", "-5")], nil),
            ([report("1800000000", "101")], nil), ([report("1800000000", "0")], 0),
        ]
        for (rows, expected) in cases {
            let parsed = LimitsReader.latestSnapshot(in: Data(rows.joined(separator: "\n").utf8), now: now)
            XCTAssertEqual(parsed?.session?.used, expected)
        }
    }

    /// The readers themselves, on made-up files: Claude's limits file with its model weeks, and a Codex session log.
    func testReaders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deskdash-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let claudeFile = dir.appendingPathComponent("claude.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"updatedAt":1800000000000,"plan":"max","rate_limits":{"seven_day":{"used_percentage":54,"resets_at":"2027-01-15T08:00:00Z"}},"weekly_models":[{"name":"Fable","used_percentage":76,"resets_at":"2027-01-15T08:00:00Z"}]}"#.utf8)
            .write(to: claudeFile)
        // Codex files its logs by day; the reader looks back from today.
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
        let codexHome = dir.appendingPathComponent("codex")
        let logs = codexHome.appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", c.year!, c.month!, c.day!))
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let event = #"{"timestamp":"2027-01-10T08:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":12,"window_minutes":300,"resets_at":1800003600},"secondary":{"used_percent":30,"window_minutes":10080,"resets_at":1800300000}}}}"#
        try Data(("{\"type\":\"session_meta\"}\n" + event + "\n").utf8).write(to: logs.appendingPathComponent("rollout-test.jsonl"))

        var cfg = Config.Limits()
        cfg.claude = claudeFile.path
        cfg.codex = codexHome.path
        let found = await LimitsReader(cfg).read(now: now)
        XCTAssertEqual(found.map(\.kind), [.claude, .codex])
        WordsTests.speak("en")
        let meters = found.flatMap { $0.meters(.init()) }
        XCTAssertEqual(meters.map(\.id), ["claude-week", "claude-week-fable", "chatgpt-5h", "chatgpt-week"])
        XCTAssertEqual(meters.map(\.value), [54, 76, 12, 30])
        XCTAssertEqual(meters[2].windowSeconds, 5 * hour)
        XCTAssertEqual(meters[3].plan, "plus")
        XCTAssertEqual(meters[2].resetsAt, now + hour)
    }
}

@MainActor
final class MeterFilesTests: XCTestCase {
    func testFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deskdash-meters-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        try write("b-openrouter.json", #"{"name":"OpenRouter","kind":"balance","value":12.4,"limit":50,"unit":"USD"}"#)
        try write("a-api.json", #"[{"id":"api","name":"API","kind":"budget","value":31.2,"limit":100},{"id":"claude-week","kind":"window","value":1}]"#)
        try write("c-broken.json", "{oops")
        try write("d-empty.json", "")
        try write("notes.txt", "not a meter")
        try write(".hidden.json", #"{"kind":"balance","value":1}"#)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub.json"), withIntermediateDirectories: true)

        var logged: [String] = []
        let files = MeterFiles(directory: dir) { logged.append($0) }
        let first = files.read(after: ["claude-week"])
        XCTAssertEqual(first.map(\.id), ["api", "b-openrouter"])  // by file name; the built-in id kept by the built-in
        XCTAssertEqual(logged.count, 2)
        XCTAssertTrue(logged.contains { $0.hasPrefix("meters/a-api.json") && $0.contains("already shown") })
        XCTAssertTrue(logged.contains { $0.hasPrefix("meters/c-broken.json") && $0.contains("not valid JSON") })

        // Read again unchanged: the same meters, nothing logged twice.
        XCTAssertEqual(files.read(after: ["claude-week"]).map(\.id), ["api", "b-openrouter"])
        XCTAssertEqual(logged.count, 2)

        // A fixed file is read again; a removed one is gone.
        try write("c-broken.json", #"{"id":"fixed","kind":"window","value":"40"}"#)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("b-openrouter.json"))
        XCTAssertEqual(files.read(after: ["claude-week"]).map(\.id), ["api", "fixed"])
        XCTAssertEqual(logged.count, 2)

        // No folder at all: no meters, no complaint.
        let none = MeterFiles(directory: dir.appendingPathComponent("missing")) { logged.append($0) }
        XCTAssertEqual(none.read().count, 0)
        XCTAssertEqual(logged.count, 2)
    }
}

final class FeedCompatibilityTests: XCTestCase {
    private let decoder = WidgetFeed.coder().1

    func testFeeds() throws {
        // A feed from before meters (what the installed feeder wrote until now) still decodes: no meters, limits kept.
        let old = #"{"version":1,"written":1800000000000,"chinese":true,"use24h":true,"pages":[],"sessions":[],"markets":[],"limits":[{"kind":"claude","plan":"max","week":{"used":54,"resetsAt":1800300000000,"length":604800},"updated":1800000000000}]}"#
        let a = try decoder.decode(WidgetFeed.self, from: Data(old.utf8))
        XCTAssertNil(a.meters)
        XCTAssertEqual(a.limits.count, 1)

        // A newer feeder's meter of a kind this build does not know is skipped, not the whole feed.
        let newer = #"{"version":1,"written":1800000000000,"chinese":false,"use24h":true,"pages":[],"sessions":[],"markets":[],"limits":[],"meters":[{"id":"x","name":"X","kind":"gauge","value":1},{"id":"or","name":"OpenRouter","kind":"balance","value":12.4,"limit":50,"unit":"USD","updatedAt":1800000000000,"someday":true},7]}"#
        let b = try decoder.decode(WidgetFeed.self, from: Data(newer.utf8))
        XCTAssertEqual(b.meters?.all.map(\.id), ["or"])
        XCTAssertEqual(b.meters?.all.first?.updatedAt, now)

        // Written and read back alike.
        var feed = WidgetFeed()
        feed.written = now
        feed.meters = MeterList([meter(.budget, 31.2, limit: 100, unit: "USD", resets: day, period: 30 * day, updated: 0)])
        let data = try WidgetFeed.coder().0.encode(feed)
        XCTAssertEqual(try decoder.decode(WidgetFeed.self, from: data), feed)
        // And an older widget, which knows no `meters`, ignores it: the keys it knows are all still there.
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertTrue(Set(["version", "written", "limits", "sessions", "markets"]).isSubset(of: Set(keys)))
    }
}

final class MeterAlertTests: XCTestCase {
    func testMeasuredAlertsOnly() throws {
        var tracker = MeterAlertTracker()
        func sample(_ used: Double, _ stamp: Double, _ reset: Double, _ threshold: Double = 20) -> Meter {
            var config = Config.Limits()
            config.alertBelow = threshold
            let report = AgentLimits(kind: .codex, plan: nil,
                                     session: UsageWindow(used: used, resetsAt: now + reset, length: 18000),
                                     week: nil, updated: now + stamp)
            return report.meters(config)[0]
        }
        let rows: [(Meter?, TimeInterval, Bool)] = [
            (sample(90, 0, 100), 0, false), (nil, 1, false), (sample(90, 0, 100), 2, false),
            (sample(80, 3, 100), 3, false), (sample(81, 4, 100), 4, true),
            (sample(10, 2, 100), 5, false), (sample(90, 6, 100), 6, false),
            (sample(99, 7, 100), 101, false), (sample(99, 102, 200), 102, true),
            (sample(99, 103, 200, 0), 103, false), (sample(94, 104, 200, 5), 104, false),
            (sample(96, 105, 200, 5), 105, true)
        ]
        for (value, time, expected) in rows {
            XCTAssertEqual(tracker.observe(value.map { [$0] } ?? [], at: now + time), expected, "at \(time)")
        }
        let shared = RemoteStatus(id: "example", name: "Example", written: now, meters: [sample(90, 0, 100, 0)])
        let data = try shared.encodedReport(delivery: .direct)
        let copy = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
        XCTAssertEqual(copy.meters?.all.first?.planBelowAlert, false)
    }

    func testMissingAndOldSamples() {
        var tracker = MeterAlertTracker()
        XCTAssertFalse(tracker.observe([], at: now))
        for age: Double? in [nil, -21601, 121] {
            XCTAssertFalse(tracker.observe([meter(.window, 99, updated: age)], at: now))
        }
        let projected = meter(.window, 50, resets: 15000, period: 18000, updated: -1)
        XCTAssertEqual(projected.reading(at: now).level, .runningOut)
        XCTAssertFalse(tracker.observe([projected], at: now))
        XCTAssertTrue(tracker.observe([meter(.window, 99, updated: 0)], at: now))
    }
}
