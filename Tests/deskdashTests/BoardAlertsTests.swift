import Foundation
import XCTest
@testable import deskdash

final class BoardAlertsTests: XCTestCase {
    private let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)) + 3600

    func testCrossingsAndRecovery() {
        var settings = PhoneSettings()
        settings.boardEnabled = true
        settings.boardCards = [.battery]
        settings[limit: .battery] = 20
        var tracker = BoardAlertTracker()
        func sample(_ seconds: Double, _ level: Double, _ id: String = "lab") -> RemoteStatus {
            RemoteStatus(id: id, name: "Lab", written: start + seconds,
                         battery: .init(level: level, charging: false, onPower: false, minutesLeft: nil, lowPower: false))
        }
        let rows: [(Double, Double, Double, Bool)] = [
            (0, 0, 0.3, false), (1, 1, 0.2, true), (1, 2, 0.2, false),
            (0, 3, 0.5, false), (4, 4, 0.18, false), (5, 5, 0.22, false),
            (6, 6, 0.2, false), (7, 400, 0.9, false), (401, 401, 0.1, false),
            (402, 402, 1.3, false), (403, 403, 0.19, false), (404, 404, 0.23, false),
            (405, 405, 0.19, true)
        ]
        for (written, read, level, fire) in rows {
            XCTAssertEqual(tracker.observe([sample(written, level)], settings: settings, at: start + read),
                           fire ? [.battery] : [], "at \(read)")
        }
        for (index, id) in ["lab", "other", "other", "other"].enumerated() {
            let t = Double(index + 410)
            if index == 3 { settings[limit: .battery] = 40 }
            let mac = sample(t, [0.6, 0.1, 0.3, 0.3][index], id)
            XCTAssertEqual(tracker.observe([mac], settings: settings, at: start + t), [])
        }
        XCTAssertTrue(settings.warning(.battery, mac: sample(414, 0.3), at: start + 414))
        settings.boardEnabled = false
        XCTAssertFalse(settings.warning(.battery, mac: sample(414, 0.3), at: start + 414))
        XCTAssertEqual(tracker.observe([sample(414, 0.3)], settings: settings, at: start + 414), [])
    }

    func testDelayedReportsAcrossMissingFields() {
        var settings = PhoneSettings()
        settings.waitingAlerts = true
        settings.boardEnabled = true
        settings.boardCards = [.battery]
        settings[limit: .battery] = 20
        for initial in [true, false] {
            var tracker = PhoneAttentionTracker()
            // A newer report with withheld fields supersedes delayed readings
            // without proving either a new crossing or a recovery.
            let rows: [(Int, Bool?, Bool)] = [
                (0, initial, false), (3, nil, false), (1, !initial, false),
                (2, !initial, false), (3, !initial, false), (4, initial, false), (5, false, false),
                (6, nil, false), (7, true, true), (8, true, false)
            ]
            for (stamp, state, fire) in rows {
                var mac = RemoteStatus(id: "lab", name: "Lab", written: start + Double(stamp))
                if let state {
                    mac.agents = .init(waiting: state ? 1 : 0)
                    mac.battery = .init(level: state ? 0.1 : 0.6, charging: false,
                                        onPower: false, minutesLeft: nil, lowPower: false)
                }
                let alerts = tracker.observe([mac], meters: [], settings: settings, at: start + 10)
                XCTAssertEqual(alerts.waiting.contains(mac.id), fire, "waiting at \(stamp)")
                XCTAssertEqual(alerts.board[mac.id]?[.battery] != nil, fire, "battery at \(stamp)")
            }
        }
    }

    func testDailyUsageNeedsVerifiedWindow() {
        var settings = PhoneSettings()
        settings.boardEnabled = true
        settings.boardCards = [.tokens]
        settings[limit: .tokens] = 10_000
        var tracker = BoardAlertTracker()
        for (seconds, total, stamped, fire) in [(0, 42, true, false), (60, 11000, false, false),
            (120, 10000, true, true), (180, 9900, true, false), (240, 10100, true, false),
            (86400, 12000, true, true)] {
            let now = start + Double(seconds)
            var usage = RemoteStatus.Tokens(today: total, week: total, byAgent: [:], weekByAgent: [:])
            if stamped { usage.stamp(at: now) }
            let mac = RemoteStatus(id: "lab", name: "Lab", written: now, tokens: usage)
            XCTAssertEqual(tracker.observe([mac], settings: settings, at: now), fire ? [.tokens] : [], "at \(seconds)")
        }
    }

    func testIndependentEditsAndReset() throws {
        let base = PhoneSettings()
        let a = base.editing(by: "a", at: start) { $0[limit: .cpu] = 80; $0.waitingAlerts = false }
        let b = base.editing(by: "b", at: start) { $0[limit: .battery] = 15; $0.planAlerts = false }
        var both = try XCTUnwrap(PhoneSettings.newer(a, b))
        XCTAssertEqual(both, PhoneSettings.newer(b, a))
        XCTAssertFalse(both.planAlerts)
        XCTAssertFalse(both.waitingAlerts)
        XCTAssertEqual(both[limit: .cpu], 80)
        XCTAssertEqual(both[limit: .battery], 15)
        let reset = both.editing(by: "a", at: start + 1) { $0[limit: .cpu] = 0 }
        XCTAssertEqual(PhoneSettings.newer(both, reset)?[limit: .cpu], 0)
        let (encoder, decoder) = PhoneSettings.coder()
        both.boardLimits["unknown"] = 90
        both.boardLimits[ReportCard.memory.rawValue] = -1
        XCTAssertEqual(try decoder.decode(PhoneSettings.self, from: encoder.encode(both)), PhoneSettings.newer(a, b))
    }
}

extension BoardAlertsTests {
    func testSharedCardOptionsAndVisibility() throws {
        let base = PhoneSettings().editing(by: "A", at: start) {
            $0.boardEnabled = true
            $0.boardCards = [.cpu, .battery, .agents, .clock, .date]
            $0[limit: .battery] = 20
        }
        let phone = base.editing(by: "B", at: start + 1) { $0[fullWidth: .agents] = true }
        let desktop = base.editing(by: "C", at: start + 2) { $0[conditional: .battery] = true }
        let merged = try XCTUnwrap(PhoneSettings.newer(phone, desktop))
        XCTAssertEqual(merged, PhoneSettings.newer(desktop, phone))
        let (encoder, decoder) = PhoneSettings.coder()
        var settings = try decoder.decode(PhoneSettings.self, from: encoder.encode(merged))
        let mac = RemoteStatus(id: "lab", name: "Lab", written: start,
                               battery: .init(level: 0.4, charging: false, onPower: false, minutesLeft: nil, lowPower: false))
        var low = mac
        low.battery?.level = 0.2
        let cases: [(RemoteStatus?, Date, Bool)] = [(mac, start, false), (low, start, true),
                                                     (nil, start, true), (mac, start + 3600, true)]
        for (sample, date, visible) in cases {
            XCTAssertEqual(settings.cardRows(columns: 2, mac: sample, at: date),
                           [visible ? [.cpu, .battery] : [.cpu], [.agents], [.clock, .date]])
        }
        var history = ReportHistory()
        history.record(&settings) { $0[fullWidth: .agents] = false; $0[limit: .battery] = 0 }
        XCTAssertEqual(settings.cardRows(columns: 3, mac: mac, at: start), [[.cpu, .battery, .agents], [.clock, .date]])
        history.step(&settings, redo: false)
        XCTAssertEqual(settings.cardRows(columns: 3, mac: mac, at: start), [[.cpu], [.agents], [.clock, .date]])
    }
}

extension BoardAlertsTests {
    func testSimultaneousRoutesAndLiveRevalidation() {
        var settings = PhoneSettings()
        settings.boardEnabled = true
        settings.boardCards = [.battery]
        settings.boardSource = "one"
        settings[limit: .battery] = 20
        var tracker = PhoneAttentionTracker()
        func reports(_ second: Double, _ waiting: Int, _ level: Double) -> [RemoteStatus] {
            ["one", "two"].map {
                RemoteStatus(id: $0, name: "Same name", written: start + second,
                             battery: .init(level: level, charging: false, onPower: false, minutesLeft: nil, lowPower: false),
                             agents: .init(waiting: waiting))
            }
        }
        func plans(_ second: Double, low: Bool) -> [Meter] {
            ["window", "week"].map {
                Meter(id: $0, name: "Same plan", label: nil, kind: .window, value: low ? 95 : 10, limit: nil, unit: nil,
                      resetsAt: start + 60, windowSeconds: 3600, updatedAt: start + second,
                      group: nil, plan: nil, warnBelow: nil, critBelow: nil, planBelowAlert: low)
            }
        }
        XCTAssertTrue(tracker.observe(reports(0, 0, 0.3), meters: plans(0, low: false), settings: settings, at: start).isEmpty)
        let macs = reports(1, 1, 0.1)
        let readings = plans(1, low: true)
        let event = tracker.observe(macs, meters: readings, settings: settings, at: start + 1)
        XCTAssertEqual(event.waiting, ["one", "two"])
        XCTAssertEqual(event.meters, ["week", "window"])
        XCTAssertEqual(event.board, ["one": [.battery: 20]])
        for offset in [1.0, 2.0, 3.0] {
            XCTAssertTrue(tracker.observe(macs, meters: readings, settings: settings, at: start + offset).isEmpty)
            XCTAssertEqual(event.current(macs, meters: readings, settings: settings, at: start + offset), event)
        }
        XCTAssertTrue(event.current(reports(2, 0, 0.5), meters: plans(2, low: false), settings: settings, at: start + 2).isEmpty)
        XCTAssertTrue(event.current(macs, meters: readings, settings: settings, at: start + 3600).isEmpty)
        XCTAssertTrue(event.current(macs, meters: readings, settings: settings, at: start + 60).meters.isEmpty)
        settings.hidden = ["one"]
        settings.planAlerts = false
        let remaining = event.current(macs, meters: readings, settings: settings, at: start + 3)
        XCTAssertEqual(remaining, PhoneAttention(waiting: ["two"]))
        settings.hidden = []
        settings.waitingAlerts = false
        settings[limit: .battery] = 15
        XCTAssertTrue(event.current(macs, meters: readings, settings: settings, at: start + 3).isEmpty)
        settings[limit: .battery] = 20
        settings.boardSource = "two"
        XCTAssertTrue(event.current(macs, meters: readings, settings: settings, at: start + 3).isEmpty)
        var merged = remaining
        merged.include(event)
        merged.include(event)
        XCTAssertEqual(merged, event)
    }
}

extension BoardAlertsTests {
    func testHiddenWaitsResumeWithoutAnAlertForOldWork() {
        for initiallyHidden in [true, false] {
            var settings = PhoneSettings()
            var tracker = PhoneAttentionTracker()
            func events(_ seconds: Double, _ count: Int?, _ other: Int) -> Set<String> {
                let time = start + seconds
                let reports = [
                    RemoteStatus(id: "sample", name: "Example", written: time,
                                 agents: count.map { .init(waiting: $0) }),
                    RemoteStatus(id: "other", name: "Example", written: time, agents: .init(waiting: other))
                ]
                return tracker.observe(reports, meters: [], settings: settings, at: time).waiting
            }
            if !initiallyHidden { XCTAssertTrue(events(0, 0, 0).isEmpty) }
            settings.hidden = ["sample"]
            XCTAssertTrue(events(1, 1, 0).isEmpty)
            settings.hidden = []
            XCTAssertEqual(events(2, nil, 1), ["other"])
            XCTAssertTrue(events(3, 2, 1).isEmpty)
            XCTAssertEqual(events(4, 3, 1), ["sample"])
            XCTAssertTrue(events(5, 3, 1).isEmpty)
        }
    }
}
