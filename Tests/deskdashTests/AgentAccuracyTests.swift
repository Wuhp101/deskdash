import Foundation
import XCTest
@testable import deskdash

final class AgentAccuracyTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testEvidence() {
        let rows: [(String, String?, AgentSession.State)] = [
            ("idle", "Stop", .replyEnded), ("idle", "StopFailure", .failed), ("idle", "Interrupt", .interrupted),
            ("idle", nil, .idle), ("completed", nil, .done), ("canceled", nil, .cancelled),
            ("waiting", nil, .waiting), ("busy", nil, .working), ("unrecognized", nil, .unknown),
        ]
        for (status, event, expected) in rows {
            XCTAssertEqual(AgentsService.state(status, event: event, since: now, started: now - 1, now: now,
                                               cfg: Config.Agents()), expected, status)
        }
        for since in [now - 120, now + 120] {
            XCTAssertEqual(AgentsService.state("done", since: since, started: now, now: now, cfg: Config.Agents()), .unknown)
        }
    }

    func testTransitions() {
        func sample(_ state: AgentSession.State, _ offset: Double) -> AgentSession {
            AgentSession(id: "sample", kind: .codex, name: "Example", project: "", state: state,
                         since: now + offset, detail: nil)
        }
        for outcome in [AgentSession.State.failed, .cancelled, .interrupted, .replyEnded, .idle, .unknown, .done] {
            var tracker = SessionTracker()
            XCTAssertFalse(tracker.observe([sample(.waiting, 0)], now: now).waiting)
            let working = sample(.working, 1)
            let result = tracker.observe([working, sample(.waiting, 0)], now: now + 1)
            XCTAssertEqual(result.sessions, [working])
            XCTAssertFalse(result.waiting)
            _ = tracker.observe([], now: now + 2)
            let end = sample(outcome, 3)
            XCTAssertEqual(tracker.observe([end, end], now: now + 3).finished, outcome == .done)
            XCTAssertFalse(tracker.observe([end], now: now + 4).finished)
            XCTAssertFalse(tracker.observe([sample(.waiting, 0)], now: now + 5).waiting)
            XCTAssertTrue(tracker.observe([sample(.waiting, 6)], now: now + 6).waiting)
            XCTAssertFalse(tracker.observe([sample(.waiting, 6)], now: now + 7).waiting)
        }
    }

    func testSharedOrder() {
        func row(_ state: String, _ age: Double) -> WidgetFeed.Session {
            .init(kind: "example", name: "Example", project: "", state: state, since: now - age)
        }
        let expected = [row("waiting", 70), row("waiting", 4), row("failed", 2), row("working", 8),
                        row("working", 100), row("done", 3), row("future", 1), row("idle", 8)]
        XCTAssertEqual(expected.reversed().sorted(by: WidgetFeed.Session.comesFirst), expected)
    }

    func testWindowExpiry() {
        for length in [0.0, 18000, 604800] {
            let window = UsageWindow(used: 98, resetsAt: now, length: length)
            XCTAssertEqual(window.at(now - 1)?.left, 2)
            XCTAssertNil(window.at(now))
            XCTAssertNil(window.at(now + 604801))
        }
    }
}

extension AgentAccuracyTests {
    @MainActor
    func testHookSelectionAndFreshness() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var cfg = try JSONDecoder().decode(Config.Agents.self, from: Data("{}".utf8))
        cfg.stateDir = folder.path
        let rows: [(String, String, Double, Double, String)] = [
            ("claude", "one", 1, 0, "waiting"), ("Codex", "two", 4, 3, "busy"),
            ("local", "three", 901, 901, "waiting"), ("custom", "four", 1200, 1, "busy"),
            ("codex", "future", -70, -70, "busy"), ("codex", "invalid", 1, 2, "busy"),
            ("codex", "expired", 90000, 90000, "busy"), ("codex", "", 0, 0, "done")
        ]
        for (agent, id, since, update, state) in rows {
            let event: [String: Any] = ["agent": agent, "sessionId": id, "status": state,
                                        "updatedAt": (now - update).ms, "statusUpdatedAt": (now - since).ms]
            try JSONSerialization.data(withJSONObject: event).write(to: folder.appendingPathComponent(id + ".json"))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.json"),
                                                   withDestinationURL: folder.appendingPathComponent("one.json"))
        let all = AgentsService.hookSessions(cfg, now: now)
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(all.first { $0.id == "local-three" }?.state, .unknown)
        XCTAssertEqual(all.first { $0.id == "custom-four" }?.state, .working)
        for (claude, codex, other, expected): (Bool, Bool, Bool, [String]) in [
            (false, true, false, ["codex-two"]), (true, false, false, ["claude-one"]),
            (false, false, true, ["custom-four", "local-three"]), (false, false, false, [])
        ] {
            cfg.claude = claude
            cfg.codex = codex
            cfg.otherHooks = other
            XCTAssertEqual(AgentsService.hookSessions(cfg, now: now).map(\.id).sorted(), expected)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("expired.json").path))
    }

    func testRepeatedUpdatesAndConflicts() {
        func row(_ state: AgentSession.State, _ started: Double, _ updated: Double) -> AgentSession {
            AgentSession(id: "same", kind: .claude, name: "Test", project: "", state: state,
                         since: now + started, detail: nil, updatedAt: now + updated)
        }
        let busy = row(.working, -20, -1)
        let old = row(.waiting, -10, -10)
        let conflict = row(.done, -20, -1)
        for pair in [[busy, old], [old, busy]] {
            var tracker = SessionTracker()
            XCTAssertEqual(tracker.observe(pair, now: now).sessions, [busy])
            XCTAssertFalse(tracker.observe([old], now: now).waiting)
            let changed = tracker.observe([busy, conflict], now: now)
            XCTAssertEqual(changed.sessions.first?.state, .unknown)
            XCTAssertFalse(changed.finished)
        }
        var tracker = SessionTracker()
        _ = tracker.observe([], now: now)
        XCTAssertTrue(tracker.observe([old], now: now).waiting)
        XCTAssertFalse(tracker.observe([row(.waiting, -10, -2)], now: now).waiting)
        XCTAssertEqual(tracker.observe([busy, row(.done, 80, 80)], now: now).sessions, [busy])
    }
}
