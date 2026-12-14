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
