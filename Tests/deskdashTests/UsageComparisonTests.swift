import XCTest
@testable import deskdash

final class UsageComparisonTests: XCTestCase {
    private func table(_ rows: String) -> Data { Data((UsageComparison.header + "\n" + rows).utf8) }

    func testArgumentsAndInput() throws {
        let args = ["tokens", "--compare-usage", "codex", "UTC"]
        XCTAssertEqual(try Options.parse(args).comparison?.source, .codex)
        for bad in [args + ["--watch"], args + ["--audit-day", "2026-01-01"],
                    args + Array(args.dropFirst()), ["tokens", "--compare-usage", "codex"],
                    ["tokens", "--compare-usage", "invalid", "UTC"],
                    ["tokens", "--compare-usage", "codex", "Local/Unknown"],
                    ["tokens", "--watch"] + args.dropFirst(), ["limits"] + args.dropFirst()] {
            XCTAssertThrowsError(try Options.parse(Array(bad)))
        }
        let good = "2024-02-29,5,2,1,8"
        let valid = try UsageComparison.parse(table(good + "\r\n2024-03-01,0,0,0,0\r\n"))
        XCTAssertEqual(valid.count, 2)
        XCTAssertEqual(valid[try XCTUnwrap(LocalDay.day(key: "2024-02-29"))]?.total, 8)
        for bad in ["", "\n", good + "\n" + good, "2023-02-29,5,2,1,8", "2024-02-29,1,1,1,2",
                    "2024-02-29,-1,3,2,4", good + ",private", "2024-02-29,1,,2,3",
                    "2024-02-29,\(Int.max),1,1,\(Int.max)", "private-example,0,0,0,0"] {
            XCTAssertThrowsError(try UsageComparison.parse(table(bad))) { error in
                XCTAssertFalse(String(describing: error).contains("private"))
            }
        }
        for bad in [Data([255]), Data(good.utf8), Data(repeating: 0, count: UsageComparison.limit + 1)] {
            XCTAssertThrowsError(try UsageComparison.parse(bad))
        }
    }

    func testSourceIsolationTimeZonesAndCategoryDrift() async throws {
        WordsTests.speak("en")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("source")
        let archive = home.appendingPathComponent("archived_sessions")
        let sibling = root.appendingPathComponent("source-extra/sessions")
        for dir in [archive, sibling] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        func event(_ time: String, _ id: String) -> String {
            #"{"timestamp":"\#(time)","type":"token_usage_record","payload":{"response_id":"\#(id)","usage":{"input_tokens":10,"cached_input_tokens":7,"output_tokens":4}}}"# + "\n"
        }
        // US spring transition day. The second event occurs just after midnight UTC the following day.
        let first = event("2026-03-08T09:59:59Z", "private-example")
        let second = event("2026-03-09T00:01:00Z", "second")
        try (first + second).write(to: archive.appendingPathComponent("rollout-local.jsonl"), atomically: true, encoding: .utf8)
        try event("2026-03-08T10:01:00Z", "other").write(to: sibling.appendingPathComponent("rollout-other.jsonl"),
                                                        atomically: true, encoding: .utf8)
        let file = root.appendingPathComponent("history.json")
        try Data("unchanged".utf8).write(to: file)
        let cfg = Config.Tokens(claude: "", codex: home.path, gemini: "", muse: "", history: file.path)
        let rows: [(String, String, Int32, String)] = [
            ("UTC", "2026-03-09,3,7,4,14\n2026-03-08,3,7,4,14", 0, "Equal: 2."),
            ("America/Los_Angeles", "2026-03-08,6,14,8,28", 0, "logs  6  14  8  28"),
            ("Asia/Macau", "2026-03-08,4,6,4,14", 1, "logs-minus-provider  -1  1  0  0"),
            ("UTC", "2026-03-10,0,0,0,0", 3, "logs  unavailable"),
            ("UTC", "2026-03-10,1,0,0,1\n2026-03-08,1,2,3,6", 3, "Different: 1. Unavailable: 1.")
        ]
        for (zone, csv, status, expected) in rows {
            let comparison = try UsageComparison(source: "codex", zone: zone)
            let result = try await comparison.compare(table(csv), config: cfg)
            XCTAssertEqual(result.status, status, zone)
            XCTAssertTrue(result.report.contains(expected), result.report)
            XCTAssertFalse(result.report.contains(root.path))
            XCTAssertFalse(result.report.contains("private-example"))
        }
        try Data("{".utf8).write(to: archive.appendingPathComponent("rollout-incomplete.jsonl"))
        let comparison = try UsageComparison(source: "codex", zone: "UTC")
        let result = try await comparison.compare(table("2026-03-08,3,7,4,14"), config: cfg)
        XCTAssertEqual(result.status, 3)
        XCTAssertFalse(result.report.contains("logs-minus-provider"))
        XCTAssertEqual(try Data(contentsOf: file), Data("unchanged".utf8))
    }

    func testDamagedUsageCannotProduceFalseEquality() async throws {
        WordsTests.speak("en")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cfg = Config.Tokens(claude: root.path, codex: root.path, gemini: "", muse: root.path, history: "")
        let claude = #"{"timestamp":"2026-03-08T12:00:00Z","type":"assistant","message":{"id":"a","usage":{"input_tokens":3,"cache_read_input_tokens":7,"output_tokens":4}}}"#
        let codex = #"{"timestamp":"2026-03-08T12:00:00Z","type":"token_usage_record","payload":{"response_id":"a","usage":{"input_tokens":10,"cached_input_tokens":7,"output_tokens":4}}}"#
        let muse = #"{"recorded_at":1772971200,"stream":{"id":"demo"},"sequence":1,"payload_type":"runtime.session","payload":{"event":{"kind":"model_completed","usage":{"input_tokens":10,"cached_tokens":7,"output_tokens":4}}}}"#
        let rows = [
            ("claude", "project/job.jsonl", claude, claude.replacingOccurrences(of: "2026-03-08", with: "private-example"),
             #"{"type":"assistant","message":{"model":"<synthetic>","usage":{}}}"#),
            ("codex", "sessions/rollout-demo.jsonl", codex, codex.replacingOccurrences(of: ":7", with: ":11"),
             #"{"type":"event_msg","payload":{"type":"token_count","info":null}}"#),
            ("muse", "sessions/demo/session.jsonl", muse, muse.replacingOccurrences(of: ":7", with: ":-7"),
             #"{"payload_type":"workflow_child_lifecycle","payload":{"event":{"kind":"model_completed"}}}"#)
        ]
        for (source, path, valid, invalid, unrelated) in rows {
            let log = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let command = try UsageComparison(source: source, zone: "UTC")
            var samples = [invalid, String(valid.dropLast()), unrelated]
            if source != "claude" {
                samples.append(valid.replacingOccurrences(of: "output_tokens\":4", with: "output_tokens\":5"))
                samples.append(source == "codex"
                    ? valid.replacingOccurrences(of: "2026-03-08", with: "2026-03-09")
                    : valid.replacingOccurrences(of: "1772971200", with: "1773057600"))
            }
            for extra in samples {
                let body = [valid, valid, extra, ""].joined(separator: "\n")
                try Data(body.utf8).write(to: log)
                let result = try await command.compare(table("2026-03-08,3,7,4,14"), config: cfg)
                let accepted = extra == unrelated
                XCTAssertEqual(result.status, accepted ? 0 : 3, source + result.report)
                XCTAssertEqual(result.report.contains("logs-minus-provider"), accepted, source)
                XCTAssertFalse(result.report.contains("private-example"))
            }
        }
    }
}

extension UsageComparisonTests {
    func testGeminiCopiedSessionsAndCacheAmbiguity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chats = root.appendingPathComponent("tmp/demo/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let cfg = Config.Tokens(claude: "", codex: "", gemini: root.path, muse: "", history: "")
        let command = try UsageComparison(source: "gemini", zone: "UTC")
        let reply = #"{"id":"reply","model":"demo","timestamp":"2026-03-08T23:59:59Z","tokens":{"input":10,"cached":7,"output":4,"total":14}}"#
        func session(_ id: String, _ rows: String) -> Data {
            Data(#"{"sessionId":"\#(id)","messages":[\#(rows)]}"#.utf8)
        }
        try session("sample", reply).write(to: chats.appendingPathComponent("first.json"))
        let copy = chats.appendingPathComponent("other.json")
        let next = reply.replacingOccurrences(of: "08T23:59:59", with: "09T00:00:00")
        let cases = [
            ("sample", reply, 0),
            ("sample", next, 3),
            ("sample", reply.replacingOccurrences(of: "10,", with: "9,").replacingOccurrences(of: ":14", with: ":13"), 3),
            ("sample", reply + "," + next.replacingOccurrences(of: "reply", with: "later"), 0),
            ("independent", reply, 1),
            ("independent", reply.replacingOccurrences(of: ",\"total\":14", with: ""), 3)
        ]
        for (id, row, expected) in cases {
            try session(id, row).write(to: copy)
            let result = try await command.compare(table("2026-03-08,3,7,4,14"), config: cfg)
            XCTAssertEqual(Int(result.status), expected, result.report)
            XCTAssertEqual(result.report.contains("logs-minus-provider"), expected != 3)
        }
    }
}

extension UsageComparisonTests {
    func testClaudeComparisonRequiresUnambiguousReplies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("sample")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cfg = Config.Tokens(claude: root.path, codex: "", gemini: "", muse: "", history: "")
        let command = try UsageComparison(source: "claude", zone: "UTC")
        func row(_ message: String, _ request: String, _ output: Int, uuid: String = "") -> String {
            #"{"type":"assistant","timestamp":"2026-03-08T03:00:00Z","requestId":"\#(request)","uuid":"\#(uuid)","message":{"id":"\#(message)","usage":{"input_tokens":2,"output_tokens":\#(output)}}}"# + "\n"
        }
        let final = row("reply", "private-request", 4)
        let partial = row("reply", "", 1)
        let fallback = row("", "private-request", 4)
        let rows: [(String, Int32)] = [
            (partial + final + final, 0), (final + partial, 0), (fallback + fallback, 0),
            (row("", "", 4), 3), (row("", "", 4, uuid: "event"), 3),
            (final + fallback, 3), (fallback + final, 3), (final + row("other", "private-request", 2), 3)
        ]
        for (index, item) in rows.enumerated() {
            try Data(item.0.utf8).write(to: folder.appendingPathComponent("session.jsonl"), options: .atomic)
            // A duplicated reply could even appear to agree with an unrelated provider total.
            let csv = [5, 6].contains(index) ? "2026-03-08,4,0,8,12" : "2026-03-08,2,0,4,6"
            let result = try await command.compare(table(csv), config: cfg)
            XCTAssertEqual(result.status, item.1, "case \(index)")
            XCTAssertEqual(result.report.contains("logs-minus-provider"), item.1 == 0)
            XCTAssertFalse(result.report.contains("private-request"))
        }
    }
}
