import Foundation
import XCTest
@testable import deskdash

final class UsageReplayTests: XCTestCase {
    func testRolloutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func total(_ time: Int, _ input: Int, _ cached: Int, _ output: Int) -> String {
            #"{"timestamp":"2026-01-02T12:00:0\#(time)Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)}}}}"#
        }
        let malformed = #"{"timestamp":"2026-01-02T12:00:00Z","type":"token_usage_record","payload":{"usage":{}}}"#
        let record = #"{"timestamp":"2026-01-02T12:00:00Z","type":"token_usage_record","payload":{"response_id":"sample","usage":{"input_tokens":10,"cached_input_tokens":7,"output_tokens":4,"reasoning_output_tokens":2}}}"#
        let start = total(1, 100, 80, 30)
        let rows: [([String], Int)] = [
            ([start, start], 130), ([malformed, start], 130), ([record, start, record], 14),
            ([start, total(2, 110, 60, 34)], 144), ([start, total(2, 105, 101, 32)], 137),
            ([start, total(2, 3, 0, 1), start], 130), ([start, total(0, 1000, 20, 60)], 130),
            ([start, total(2, 0, 0, 0), total(3, 50, 10, 3)], 183),
            ([total(0, 10, 99, 0), total(1, -1, 0, 4)], 0),
        ]
        // A response can arrive a scan later than its cumulative summary.
        let incremental = dir.appendingPathComponent("rollout-incremental.jsonl")
        try (start + "\n").write(to: incremental, atomically: true, encoding: .utf8)
        var sum = 0
        let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
        let later = record.replacingOccurrences(of: "sample", with: "later")
        let live = TokenScanner(config)
        let clock = Date()
        for (index, row) in [("", 130), (later, 14), (later, 14), (start, 14)].enumerated() {
            let handle = try FileHandle(forWritingTo: incremental)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((row.0 + "\n").utf8))
            try handle.close()
            let result = await live.refresh(now: clock.addingTimeInterval(Double(index * 301)), save: false)
            sum = row.1
            XCTAssertEqual(result.days.values.reduce(0) { $0 + $1.total }, sum, "append step \(index)")
        }
        for (index, row) in rows.enumerated() {
            try (row.0.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("rollout-\(index).jsonl"),
                                                           atomically: true, encoding: .utf8)
            sum += row.1
            let scanner = TokenScanner(config)
            for _ in 0..<2 {
                let result = await scanner.refresh(save: false)
                XCTAssertEqual(result.days.values.reduce(0) { $0 + $1.total }, sum, "row \(index)")
            }
        }
    }
}

extension UsageReplayTests {
    func testReportingDates() {
        let day = LocalDay.number(year: 2024, month: 2, day: 29)
        let cases: [(String, Int?)] = [
            ("2024-02-29T00:00:00Z", 0), ("2024-02-29T08:00:00.123456+08:00", 0),
            ("2024-02-28T20:30:00-03:30", 0), ("2024-03-01T00:00:00+00:01", 86340),
            ("2024-02-29T00:00:00+0800", -28800), ("2024-02-29T00:00:00.0Z", 0),
            ("2023-02-29T00:00:00Z", nil), ("2024-02-30T00:00:00Z", nil),
            ("2024-02-29T24:00:00Z", nil), ("2024-02-29T00:60:00Z", nil),
            ("2024-02-29T00:00:60Z", nil), ("2024-02-29T00:00:00", nil),
            ("2024-02-29T00:00:00.Z", nil), ("2024-02-29T00:00:00+08:60", nil),
            ("2024-02-29T00:00:00+24:00", nil), ("2024-02-29T00:00:00Zextra", nil),
            ("2024-02/29T00:00:00Z", nil), ("2024-02-29T00-00-00Z", nil)
        ]
        for (text, offset) in cases {
            XCTAssertEqual(LocalDay.seconds(iso: text), offset.map { day * 86400 + $0 }, text)
        }
        for key in ["2024-02-30", "2024-02-29-extra", "2024--02-29", "2024-13-01", "0000-01-01"] {
            XCTAssertNil(LocalDay.day(key: key), key)
        }
        XCTAssertEqual(LocalDay.day(key: "2024-02-29"), day)
    }

    func testClaudeMidnightAttributionIsIndependentOfDeliveryOrder() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let day = LocalDay.of(midnight)
        let formatter = ISO8601DateFormatter()
        func row(_ id: String, _ seconds: Double, _ output: Int) -> String {
            let stamp = formatter.string(from: midnight + seconds)
            return #"{"type":"assistant","timestamp":"\#(stamp)","message":{"id":"\#(id)","usage":{"input_tokens":2,"cache_creation_input_tokens":3,"cache_read_input_tokens":20,"output_tokens":\#(output)}}}"#
        }
        let first = row("stream", -1, 1), final = row("stream", 3, 8), other = row("independent", 5, 6)
        for rows in [[first, final, other], [final, other, first, final], [other, final, first, first],
                     [final, row("stream", -1, 12), other]] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let dir = root.appendingPathComponent("demo")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("session.jsonl")
            let config = Config.Tokens(claude: root.path, codex: "", gemini: "", muse: "",
                                       history: root.appendingPathComponent("history.json").path)
            let scanner = TokenScanner(config)
            var lines = ""
            let clock = midnight + 3600
            for (index, row) in rows.enumerated() {
                lines += row + "\n"
                try lines.write(to: file, atomically: true, encoding: .utf8)
                _ = await scanner.refresh(now: clock + Double(index * 601), save: true)
            }
            for reader in [scanner, TokenScanner(config)] {
                let now = clock + 4000
                let history = await reader.refresh(now: now, save: false)
                let output = rows.contains(row("stream", -1, 12)) ? 12 : 8
                XCTAssertEqual(history.on(day - 1)[.claude], TokenCount(input: 5, cached: 20, output: output))
                XCTAssertEqual(history.on(day)[.claude], TokenCount(input: 5, cached: 20, output: 6))
                XCTAssertTrue(history.verified(at: now))
                XCTAssertEqual(history.report(at: now)?.week, 56 + output)
            }
        }
    }

    func testClaudeStreamAndCopies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("example")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("session.jsonl")
        let config = Config.Tokens(claude: root.path, codex: "", gemini: "", muse: "", history: "")
        let scanner = TokenScanner(config)
        let midnight = Calendar.current.startOfDay(for: Date())
        let clock = midnight + 3600
        let day = LocalDay.of(midnight)
        let formatter = ISO8601DateFormatter()
        func row(_ id: String, _ delta: Double, _ output: Int, request: String = "", type: String = "assistant") -> String {
            let time = formatter.string(from: midnight + delta)
            let req = request.isEmpty ? "" : #""requestId":"\#(request)","#
            let key = id.isEmpty ? "" : #""id":"\#(id)","#
            return #"{"type": "\#(type)",\#(req)"timestamp":"\#(time)","message":{\#(key)"usage":{"input_tokens":2,"cache_creation_input_tokens":3,"cache_read_input_tokens":20,"output_tokens":\#(output)}}}"#
        }
        let empty = #"{"type":"assistant","timestamp":"\#(formatter.string(from: midnight - 5))","message":{"id":"two","usage":{}}}"#
        let partial = row("one", -2, 1)
        let final = row("one", 3, 8, request: "call")
        let second = row("", 4, 4, request: "another")
        let rows: [(String, Int, Int)] = [
            (partial, 1, 0), (final, 8, 0), (partial, 8, 0), (second, 8, 29),
            (second, 8, 29), (row("invalid", 5, -4), 8, 29),
            (row("other", 6, 8, type: "user"), 8, 29), (row("two", 7, 2), 8, 56), (empty, 8, 56)
        ]
        var lines = ""
        for (i, item) in rows.enumerated() {
            lines += item.0 + "\n"
            try lines.write(to: file, atomically: true, encoding: .utf8)
            let history = await scanner.refresh(now: clock + Double(301 * i), save: false)
            XCTAssertEqual(history.on(day - 1)[.claude], TokenCount(input: 5, cached: 20, output: item.1), "append \(i)")
            XCTAssertEqual(history.on(day)[.claude].total, item.2, "append \(i)")
        }
        let replay = await TokenScanner(config).refresh(save: false)
        XCTAssertEqual(replay.on(day - 1)[.claude].total, 33)
        XCTAssertEqual(replay.on(day)[.claude].total, 56)
    }
}

extension UsageReplayTests {
    func testDamagedHistoryRetainsOriginalAndEarlierBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("history.json")
        let previous = file.appendingPathExtension("unreadable")
        let text = #"{"days":{"2024-02-29":{"claude":{"input":9}},"2024-02-30":{"claude":{"input":10}},"2024-03-02":{"codex":{"cached":-2}}}}"#
        try text.write(to: file, atomically: true, encoding: .utf8)
        try "earlier".write(to: previous, atomically: true, encoding: .utf8)
        let row = #"{"timestamp":"2026-01-02T12:00:00Z","type": "token_usage_record","payload":{"response_id":"example","usage":{"input_tokens":3,"output_tokens":1}}}"#
        try (row + "\n").write(to: logs.appendingPathComponent("rollout-test.jsonl"), atomically: true, encoding: .utf8)
        let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: file.path)
        let live = TokenScanner(config)
        for save in [false, true] {
            let result = await live.refresh(save: save)
            XCTAssertEqual(result.days.values.reduce(0) { $0 + $1.total }, 13)
            let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            let backups = files.filter { $0.lastPathComponent.hasPrefix("history.json.unreadable.") }
            XCTAssertEqual(backups.count, save ? 1 : 0)
            if save {
                XCTAssertEqual(try String(contentsOf: XCTUnwrap(backups.first), encoding: .utf8), text)
            } else {
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
            }
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "earlier")
        }
        let restored = await TokenScanner(config).refresh(save: false)
        XCTAssertEqual(restored.days.count, 2)
        XCTAssertEqual(restored.days.values.reduce(0) { $0 + $1.total }, 13)
    }
}

extension UsageReplayTests {
    func testArchiveTransitionKeepsOneRollout() async throws {
        guard let zstd = Zstd.path else { throw XCTSkip("Optional zstd executable unavailable") }
        let first = #"{"timestamp":"2026-01-02T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"output_tokens":5}}}}"#
        let next = #"{"timestamp":"2026-01-02T12:01:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":25,"output_tokens":6}}}}"#
        let record = #"{"timestamp":"2026-01-02T12:01:00Z","type":"token_usage_record","payload":{"response_id":"example","usage":{"input_tokens":7,"output_tokens":3}}}"#
        for (suffix, expected) in [("", 25), (next, 31), (record, 10), (record + "\n", 10)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let archive = root.appendingPathComponent("archived_sessions")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            let file = archive.appendingPathComponent("rollout-demo.jsonl")
            try (first + "\n").write(to: file, atomically: true, encoding: .utf8)
            let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
            let scanner = TokenScanner(config)
            let now = Date()
            let original = await scanner.refresh(now: now, save: false)
            XCTAssertEqual(original.days.values.reduce(0) { $0 + $1.total }, 25)
            try (first + "\n" + suffix).write(to: file, atomically: true, encoding: .utf8)
            let compressed = file.appendingPathExtension("zst")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: zstd)
            process.arguments = ["-q", file.path, "-o", compressed.path]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("original"))
            if suffix.hasSuffix("\n") {
                let valid = try Data(contentsOf: compressed)
                try (valid + Data([1, 2, 3, 4, 5])).write(to: compressed, options: .atomic)
                let damaged = await scanner.refresh(now: now + 301, save: false)
                XCTAssertEqual(damaged.days.values.reduce(0) { $0 + $1.total }, 25)
                try valid.write(to: compressed, options: .atomic)
            }
            for step in [1, 302, 603] {
                let elapsed = (suffix.hasSuffix("\n") ? 301 : 0) + step
                let result = await scanner.refresh(now: now + Double(elapsed), save: false)
                XCTAssertEqual(result.days.values.reduce(0) { $0 + $1.total }, expected)
            }
            let replay = await TokenScanner(config).refresh(save: false)
            XCTAssertEqual(replay.days.values.reduce(0) { $0 + $1.total }, expected)
        }
    }
}

extension UsageReplayTests {
    func testAuditArguments() throws {
        let option = try Options.parse(["tokens", "--audit-day", "2024-02-29"])
        XCTAssertEqual(option.auditDay, LocalDay.day(key: "2024-02-29"))
        for args in [["tokens", "--audit-day"], ["tokens", "--audit-day", "2023-02-29"],
                     ["tokens", "--watch", "--audit-day", "2024-02-29"],
                     ["tokens", "--audit-day", "2024-02-29", "--watch"],
                     ["limits", "--audit-day", "2024-02-29"]] {
            XCTAssertThrowsError(try Options.parse(args))
        }
    }

    func testReadOnlyAudit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let time = "2026-02-03T04:00:00Z"
        let day = LocalDay.of(Date(timeIntervalSince1970: Double(try XCTUnwrap(LocalDay.seconds(iso: time)))))
        let key = LocalDay.key(day)
        let file = root.appendingPathComponent("history.json")
        let saved = #"{"days":{"\#(key)":{"codex":{"input":8,"cached":8,"output":10},"claude":{"input":3}}}}"#
        try saved.write(to: file, atomically: true, encoding: .utf8)
        let row = #"{"timestamp":"\#(time)","type":"token_usage_record","payload":{"response_id":"private-example","usage":{"input_tokens":10,"cached_input_tokens":7,"output_tokens":4,"reasoning_output_tokens":2}}}"#
        try (row + "\n").write(to: archive.appendingPathComponent("rollout-demo.jsonl"), atomically: true, encoding: .utf8)
        let cfg = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: file.path)
        let report = await TokenScanner.audit(cfg, day: day)
        for line in ["codex  logs  3  7  4  14", "codex  history  8  8  10  26", "codex  merged  8  8  10  26",
                     "codex  logs-minus-history  -5  -1  -6  -12", "claude  logs  unavailable"] {
            XCTAssertTrue(report.contains(line), line)
        }
        XCTAssertFalse(report.contains(root.path))
        XCTAssertFalse(report.contains("private-example"))
        let none = await TokenScanner.audit(cfg, day: day + 1)
        XCTAssertTrue(none.contains("No usage evidence"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), saved)
    }
}

extension UsageReplayTests {
    func testMissingSourceDoesNotRenewOrDoubleCounts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let online = root.appendingPathComponent("provider")
        let offline = root.appendingPathComponent("disconnected")
        let dir = online.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()) + 3600
        let time = ISO8601DateFormatter().string(from: start)
        let file = dir.appendingPathComponent("rollout-sample.jsonl")
        let row = #"{"timestamp":"\#(time)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"output_tokens":5}}}}"#
        try (row + "\n").write(to: file, atomically: true, encoding: .utf8)
        let live = TokenScanner(.init(claude: "", codex: online.path, gemini: "", muse: "", history: ""))
        for (offset, connected, expected) in [(0, true, 25), (10, false, 25), (600, false, 25),
                                               (601, true, 25), (910, true, 25), (920, true, 30)] {
            if offset == 10 { try FileManager.default.moveItem(at: online, to: offline) }
            if offset == 601 { try FileManager.default.moveItem(at: offline, to: online) }
            if offset == 920 {
                let next = row.replacingOccurrences(of: "20,", with: "25,")
                try (row + "\n" + next + "\n").write(to: file, atomically: true, encoding: .utf8)
            }
            let now = start + Double(offset)
            let result = await live.refresh(now: now, save: false)
            XCTAssertEqual(result.on(LocalDay.of(now)).total, expected, "retained at \(offset)")
            XCTAssertEqual(result.unreadLogs, connected ? 0 : 1, "diagnostic at \(offset)")
            XCTAssertEqual(result.report(at: now)?.today, connected ? expected : nil, "at \(offset)")
        }
    }

    func testInterruptedSessionRewrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("tmp/sample/chats")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Calendar.current.startOfDay(for: Date()) + 7200
        let time = ISO8601DateFormatter().string(from: now)
        let file = dir.appendingPathComponent("session.json")
        let live = TokenScanner(.init(claude: "", codex: "", gemini: root.path, muse: "", history: ""))
        let valid = #"{"startTime":"\#(time)","messages":[{"model":"example","tokens":{"input":4,"output":3}}]}"#
        let rows: [(String, Int?)] = [(valid, 7), (String(repeating: " ", count: valid.utf8.count), nil),
                                      ("{", nil), ("{}", nil), (valid, 7),
                                      (valid.replacingOccurrences(of: ":3}", with: ":8}"), 12),
                                      (valid.replacingOccurrences(of: ":3}", with: ":12}"), 16)]
        for (index, row) in rows.enumerated() {
            try row.0.write(to: file, atomically: true, encoding: .utf8)
            let date = now + Double(index * 10)
            let result = await live.refresh(now: date, save: false)
            XCTAssertEqual(result.report(at: date)?.today, row.1, "row \(index)")
        }
    }
}

extension UsageReplayTests {
    @MainActor
    func testWakeDiscardsInFlightScanAndChecksAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let date = Date()
        let time = ISO8601DateFormatter().string(from: date)
        let row = #"{"timestamp":"\#(time)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"output_tokens":5}}}}"#
        try (row + "\n").write(to: dir.appendingPathComponent("rollout-example.jsonl"), atomically: true, encoding: .utf8)
        let dashboard = Dashboard(config: Config())
        let service = TokensService(dash: dashboard)
        service.apply(.init(claude: "", codex: root.path, gemini: "", muse: "", history: ""), enabled: true)
        for waking in [true, false] {
            service.tick()
            XCTAssertNotNil(service.activeScan)
            if waking { service.resume() }
            for _ in 0..<200 where service.activeScan != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(service.activeScan)
            if waking {
                XCTAssertNil(dashboard.tokens)
            } else {
                XCTAssertEqual(dashboard.tokens?.on(LocalDay.of(date)).total, 25)
            }
        }
    }
}

extension UsageReplayTests {
    func testNewUnreadableLogBlocksPartialPublicationUntilQuickRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chats = root.appendingPathComponent("tmp/example/chats")
        let logs = root.appendingPathComponent("archived_sessions")
        for dir in [chats, logs] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let start = Calendar.current.startOfDay(for: Date()) + 3600
        let stamp = ISO8601DateFormatter().string(from: start)
        let codex = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"example","usage":{"input_tokens":7,"output_tokens":3}}}"#
        try (codex + "\n").write(to: logs.appendingPathComponent("rollout-example.jsonl"), atomically: true, encoding: .utf8)
        let file = chats.appendingPathComponent("session-example.json")
        let cfg = Config.Tokens(claude: "", codex: root.path, gemini: root.path, muse: "", history: "")
        let live = TokenScanner(cfg)
        let day = LocalDay.of(start)
        func session(_ usage: String) -> String {
            #"{"startTime":"\#(stamp)","messages":[{"model":"test","tokens":\#(usage)}]}"#
        }
        let partial = session(#"{"input":8,"output":-1}"#)
        let valid = session(#"{"input":8,"cached":4,"output":2,"thoughts":1,"tool":2,"total":13}"#)
        let rows: [(String?, Int?)] = [("{", nil), (nil, nil), ("", nil), (nil, nil), (partial, nil), (valid, 23), (nil, 23),
                                     (session(#"{"input":8,"output":3,"total":1}"#), nil),
                                      (session(#"{"input":8,"cached":10,"output":3,"total":11}"#), nil),
                                      (session(#"{"input":9223372036854775807,"output":2}"#), nil),
                                      (valid, 23), (session(#"{"input":8,"cached":4,"output":2,"thoughts":1,"tool":2,"total":17}"#), 27)]
        for (index, item) in rows.enumerated() {
            // In-place writes keep the folder timestamp unchanged.
            if let text = item.0 { try text.write(to: file, atomically: false, encoding: .utf8) }
            let now = start + Double(index * 10)
            let result = await live.refresh(now: now, save: false)
            XCTAssertEqual(result.on(day)[.codex].total, 10)
            XCTAssertEqual(result.report(at: now)?.today, item.1, "pass \(index)")
            if index == 0 {
                let report = await TokenScanner.audit(cfg, day: day)
                let warning = try XCTUnwrap(result.scanWarning)
                XCTAssertTrue(report.contains(warning))
                let summary = await TokensService.report(cfg)
                XCTAssertTrue(summary.contains(warning))
                XCTAssertTrue(summary.contains(Words.t("Usage unavailable")))
                XCTAssertFalse(report.contains(file.lastPathComponent))
            }
        }
    }
}

extension UsageReplayTests {
    func testUsageLineBoundariesAndUnreadableArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()) + 7200
        let stamp = ISO8601DateFormatter().string(from: start)
        let row = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"first","usage":{"input_tokens":8,"output_tokens":2}}}"#
        let next = row.replacingOccurrences(of: "first", with: "second")
        let file = dir.appendingPathComponent("rollout-test.jsonl")
        let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
        let scanner = TokenScanner(config)
        let rows: [(String, Int?)] = [(row, 10), (row + "\n", 10),
                                      (row + "\n" + next.dropLast(5), nil),
                                      (row + "\n" + next, 20), (row + "\n" + next + "\n", 20)]
        for (index, sample) in rows.enumerated() {
            let now = start + Double(index)
            try sample.0.write(to: file, atomically: false, encoding: .utf8)
            let result = await scanner.refresh(now: now, save: false)
            XCTAssertEqual(result.report(at: now)?.today, sample.1, "pass \(index)")
        }
        let archive = dir.appendingPathComponent("rollout-damaged.jsonl.zst")
        try Data([1, 2, 3, 4]).write(to: archive)
        for seconds in [10.0, 20, 320] {
            let now = start + seconds
            let result = await scanner.refresh(now: now, save: false)
            XCTAssertNil(result.report(at: now))
            XCTAssertEqual(result.unreadLogs, 1)
            XCTAssertEqual(result.on(LocalDay.of(now)).total, 20)
        }
    }
}

extension UsageReplayTests {
    func testMuseRejectsInvalidCountsBeforeDeduplication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions/2026/01/02/example")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = Config.Tokens(claude: "", codex: "", gemini: "", muse: root.path, history: "")
        func event(_ time: Int, _ usage: String) -> String {
            #"{"stream":{"id":"demo"},"sequence":1,"recorded_at":\#(time),"payload_type":"runtime.session","payload":{"event":{"kind":"model_completed","usage":{\#(usage)}}}}"#
        }
        let valid = #""input_tokens":11,"cache_read_tokens":3,"cache_write_tokens":2,"output_tokens":5"#
        let cases = [
            #""input_tokens":-1,"output_tokens":1"#,
            #""input_tokens":5,"cached_tokens":6"#,
            #""input_tokens":3,"cache_read_tokens":-1"#,
            #""input_tokens":3,"cache_write_tokens":-1"#,
            #""input_tokens":1,"output_tokens":-1"#,
            #""input_tokens":9223372036854775807"#,
            ""
        ]
        let seconds = 1_767_355_200
        for (index, invalid) in cases.enumerated() {
            let time = seconds * [1, 1000, 1_000_000][index % 3]
            let rows = [event(time, invalid), event(time, valid), event(time, valid)]
            try rows.joined(separator: "\n").write(to: dir.appendingPathComponent("session.jsonl"),
                                                  atomically: true, encoding: .utf8)
            let result = await TokenScanner(cfg).refresh(save: false)
            let day = LocalDay.of(Date(timeIntervalSince1970: Double(seconds)))
            XCTAssertEqual(result.on(day)[.muse], TokenCount(input: 10, cached: 3, output: 5), "row \(index)")
        }
    }
}

extension UsageReplayTests {
    func testCumulativeCacheCorrections() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("rollout-stream.jsonl")
        let history = root.appendingPathComponent("history.json")
        let cfg = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: history.path)
        let now = Calendar.current.startOfDay(for: Date()) + 3600
        let day = LocalDay.of(now)
        let formatter = ISO8601DateFormatter()
        let scanner = TokenScanner(cfg)
        let cases: [(Int, Int?, Int, TokenCount)] = [
            (100, 80, 30, .init(input: 20, cached: 80, output: 30)),
            (110, 60, 34, .init(input: 50, cached: 60, output: 34)),
            (110, 90, 34, .init(input: 20, cached: 90, output: 34)),
            (110, 90, 34, .init(input: 20, cached: 90, output: 34)),
            (115, nil, 35, .init(input: 25, cached: 90, output: 35)),
            (120, 100, 36, .init(input: 20, cached: 100, output: 36)),
            (0, 0, 0, .init(input: 20, cached: 100, output: 36)),
            (10, 9, 4, .init(input: 21, cached: 109, output: 40)),
            (10, 2, 4, .init(input: 28, cached: 102, output: 40))
        ]
        var text = ""
        for (index, row) in cases.enumerated() {
            let stamp = formatter.string(from: now + Double(index))
            let cache = row.1.map { "\"cached_input_tokens\":\($0)," } ?? ""
            text += #"{"timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(row.0),\#(cache)"output_tokens":\#(row.2)}}}}"# + "\n"
            try text.write(to: file, atomically: true, encoding: .utf8)
            let clock = now + Double(index * 610)
            let refreshed = await scanner.refresh(now: clock, save: true)
            XCTAssertEqual(refreshed.on(day)[.codex], row.3, "update \(index)")
            XCTAssertTrue(refreshed.verified(at: clock))
            let replay = await TokenScanner(cfg).refresh(now: clock, save: false)
            XCTAssertEqual(replay.observedToday?[.codex], row.3, "replay \(index)")
            XCTAssertTrue(replay.verified(at: clock))
        }
    }
}

extension UsageReplayTests {
    func testCodexSplitDoesNotBorrowAcrossDaysOrRollouts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
        let midnight = Calendar.current.startOfDay(for: Date())
        let today = LocalDay.of(midnight)
        let formatter = ISO8601DateFormatter()
        func row(_ second: Double, _ input: Int, _ cached: Int) -> String {
            let stamp = formatter.string(from: midnight + second)
            return #"{"timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":1}}}}"# + "\n"
        }
        try row(2, 30, 10).write(to: dir.appendingPathComponent("rollout-other.jsonl"), atomically: true, encoding: .utf8)
        let mixed = dir.appendingPathComponent("rollout-mixed.jsonl")
        let rows: [(Int, Int, TokenCount)] = [
            (110, 60, .init(input: 30, cached: 10, output: 1)),
            (110, 105, .init(input: 20, cached: 20, output: 1)),
            (110, 88, .init(input: 22, cached: 18, output: 1))
        ]
        for (input, cached, expected) in rows {
            try (row(-1, 100, 80) + row(1, 110, 85) + row(2, input, cached))
                .write(to: mixed, atomically: true, encoding: .utf8)
            let result = await TokenScanner(config).refresh(now: midnight + 3600, save: false)
            XCTAssertEqual(result.on(today - 1)[.codex], TokenCount(input: 20, cached: 80, output: 1))
            XCTAssertEqual(result.on(today)[.codex], expected)
        }
    }
}

extension UsageReplayTests {
    func testIncompleteDirectoryNeverCertifiesPartialTotals() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let good = root.appendingPathComponent("archived_sessions")
        let sessions = root.appendingPathComponent("sessions")
        let blocked = sessions.appendingPathComponent("old")
        let moved = root.appendingPathComponent("aside")
        try fm.createDirectory(at: good, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()) + 3600
        let stamp = ISO8601DateFormatter().string(from: start)
        func write(_ folder: URL, _ id: String, _ count: Int) throws {
            let row = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"\#(id)","usage":{"input_tokens":\#(count),"output_tokens":0}}}"#
            try row.write(to: folder.appendingPathComponent("rollout-\(id).jsonl"), atomically: true, encoding: .utf8)
        }
        try write(good, "a", 12)
        let config = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
        let scanner = TokenScanner(config)
        let rows: [(Double, Int?)] = [(0, 12), (301, nil), (311, nil), (321, 20), (331, 20),
                                      (650, nil), (660, nil), (670, 25), (980, 25)]
        for (offset, expected) in rows {
            switch offset {
            case 301: try Data().write(to: sessions) // path exists but cannot be listed
            case 321:
                try fm.moveItem(at: sessions, to: moved)
                try fm.createDirectory(at: blocked, withIntermediateDirectories: true)
                try write(blocked, "b", 8)
            case 650:
                let other = sessions.appendingPathComponent("private-example")
                try fm.createDirectory(at: other, withIntermediateDirectories: true)
                try write(other, "c", 5)
                try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: other.path)
                if fm.isReadableFile(atPath: other.path) {
                    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: other.path)
                    throw XCTSkip("Test process bypasses directory permissions")
                }
            case 670:
                try fm.setAttributes([.posixPermissions: 0o700],
                                     ofItemAtPath: sessions.appendingPathComponent("private-example").path)
            default: break
            }
            let now = start + offset
            let report = await scanner.refresh(now: now, save: false)
            XCTAssertEqual(report.report(at: now)?.today, expected, "step \(offset)")
            XCTAssertEqual(report.scanWarning == nil, expected != nil, "step \(offset)")
            if offset == 301 || offset == 650 {
                let csv = UsageComparison.header + "\n" + LocalDay.key(LocalDay.of(start, zone: .gmt)) + ",12,0,0,12"
                let result = try await UsageComparison(source: "codex", zone: "UTC").compare(Data(csv.utf8), config: config)
                XCTAssertEqual(result.status, 3)
                XCTAssertFalse(result.report.contains("private-example"))
                XCTAssertFalse(result.report.contains(root.path))
            }
        }
    }
}

extension UsageReplayTests {
    func testDamagedUsageStaysUnverifiedUntilRepairWithoutDoubleCounting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()) + 7200
        let stamp = ISO8601DateFormatter().string(from: start)
        let file = dir.appendingPathComponent("rollout-repair.jsonl")
        let other = dir.appendingPathComponent("rollout-good.jsonl")
        let cfg = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: "")
        let scanner = TokenScanner(cfg)
        // Anonymous records must be counted once even when another file needs replay.
        let valid = #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"usage":{"input_tokens":7,"output_tokens":3}}}"# + "\n"
        let damaged = valid.replacingOccurrences(of: ":7,", with: ":-1,")
        try Data(valid.utf8).write(to: other)
        try Data((valid + damaged).utf8).write(to: file)
        for (offset, expected, complete) in [(0, 20, false), (10, 20, false), (320, 20, false),
                                              (330, 30, false), (335, 30, false), (340, 30, false),
                                              (345, 40, true), (650, 40, true)] {
            if offset == 330 {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(valid.utf8))
                try handle.close()
            }
            if offset == 335 { try Data().write(to: file, options: .atomic) }
            if offset == 340 { try Data((valid + valid + "{").utf8).write(to: file, options: .atomic) }
            if offset == 345 {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(valid.dropFirst().utf8))
                try handle.close()
            }
            let now = start + Double(offset)
            let scan = await scanner.refresh(now: now, save: false)
            XCTAssertEqual(scan.on(LocalDay.of(now)).total, expected, "local at \(offset)")
            XCTAssertEqual(scan.unreadLogs, complete ? 0 : 1, "at \(offset)")
            XCTAssertEqual(scan.verified(at: now), complete)
            XCTAssertEqual(scan.report(at: now)?.today, complete ? expected : nil)
        }
    }

    func testDamagedUsageWindowIncludesWeekButNotOlderHistory() async throws {
        let start = Calendar.current.startOfDay(for: Date()) + 7200
        for (age, available) in [(0, false), (6, false), (7, true)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let dir = root.appendingPathComponent("project")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter()
            let when = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -age, to: start))
            let bad = #"{"type":"assistant","timestamp":"\#(stamp.string(from: when))","message":{"usage":{"input_tokens":-1}}}"#
            let good = #"{"type":"assistant","timestamp":"\#(stamp.string(from: start))","message":{"usage":{"input_tokens":8}}}"#
            try Data((bad + "\n" + good + "\n").utf8).write(to: dir.appendingPathComponent("sample.jsonl"))
            let scanner = TokenScanner(.init(claude: root.path, codex: "", gemini: "", muse: "", history: ""))
            let scan = await scanner.refresh(now: start, save: false)
            XCTAssertEqual(scan.unreadLogs, 1)
            XCTAssertEqual(scan.report(at: start)?.week, available ? 8 : nil, "age \(age)")
        }
    }
}

extension UsageReplayTests {
    func testGeminiLiveCopyConflictAndRepair() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chats = root.appendingPathComponent("tmp/demo/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let start = Calendar.current.startOfDay(for: Date()) + 7200
        let stamp = ISO8601DateFormatter().string(from: start)
        func session(_ output: Int) -> Data {
            Data(#"{"sessionId":"example","startTime":"\#(stamp)","messages":[{"id":"reply","model":"demo","tokens":{"input":4,"output":\#(output)}}]}"#.utf8)
        }
        let scanner = TokenScanner(.init(claude: "", codex: "", gemini: root.path, muse: "", history: ""))
        let main = chats.appendingPathComponent("main.json")
        let copy = chats.appendingPathComponent("copy.json")
        try session(3).write(to: main)
        for (offset, output, expected): (Double, Int?, Int?) in [(0, 3, 7), (5, 5, nil), (10, 3, 7),
                                                                 (15, 8, nil), (330, nil, 7)] {
            if let output { try session(output).write(to: copy, options: .atomic) }
            else { try FileManager.default.moveItem(at: copy, to: root.appendingPathComponent("prior")) }
            let date = start + offset
            let result = await scanner.refresh(now: date, save: false)
            XCTAssertEqual(result.report(at: date)?.today, expected, "offset \(offset)")
            XCTAssertEqual(result.on(LocalDay.of(date))[.gemini].total, 7)
            XCTAssertEqual(result.unreadLogs == 0, expected != nil)
        }
        for daysAgo in [6, 7] {
            let prior = ISO8601DateFormatter().string(from: Calendar.current.date(byAdding: .day, value: -daysAgo, to: start)!)
            for index in 1...3 {
                let row = String(decoding: session(index == 2 ? 2 : 1), as: UTF8.self)
                    .replacingOccurrences(of: stamp, with: prior)
                    .replacingOccurrences(of: "example", with: "older")
                try Data(row.utf8).write(to: chats.appendingPathComponent("old-\(index).json"), options: .atomic)
            }
            let date = start + Double(daysAgo * 600)
            let result = await scanner.refresh(now: date, save: false)
            XCTAssertEqual(result.report(at: date)?.today, daysAgo == 6 ? nil : 7)
            XCTAssertEqual(result.unreadLogs, 3)
        }
    }
}

extension UsageReplayTests {
    func testLateClaudeFragmentsWithinReportedWeek() async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let now = today + 3600
        for age in [1, 3, 5, 6] {
            let midnight = try XCTUnwrap(calendar.date(byAdding: .day, value: -age, to: today))
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let project = root.appendingPathComponent("example")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let cfg = Config.Tokens(claude: root.path, codex: "", gemini: "", muse: "", history: "")
            let live = TokenScanner(cfg)
            func fragment(_ delta: Double, _ output: Int) -> String {
                let timestamp = ISO8601DateFormatter().string(from: midnight + delta)
                return #"{"type":"assistant","timestamp":"\#(timestamp)","message":{"id":"stream","usage":{"input_tokens":3,"output_tokens":\#(output)}}}"# + "\n"
            }
            let first = fragment(5, 2)
            try Data(first.utf8).write(to: project.appendingPathComponent("one.jsonl"))
            let before = await live.refresh(now: now, save: false)
            XCTAssertEqual(before.report(at: now)?.week, 5)
            let late = fragment(-5, 1) + fragment(20, 8) + first
            try Data(late.utf8).write(to: project.appendingPathComponent("copy.jsonl"))
            for scanner in [live, TokenScanner(cfg)] {
                let after = await scanner.refresh(now: now + 601, save: false)
                XCTAssertEqual(after.on(LocalDay.of(midnight))[.claude].total, 0, "age \(age)")
                XCTAssertEqual(after.on(LocalDay.of(midnight) - 1)[.claude].total, 11, "age \(age)")
                XCTAssertEqual(after.report(at: now + 601)?.week ?? 0, age == 6 ? 0 : 11)
            }
        }
    }
}

extension UsageReplayTests {
    func testOverflowPreservesLastGoodHistoryAndRecovers() async throws {
        let now = Calendar.current.startOfDay(for: Date()) + 3600
        let formatter = ISO8601DateFormatter()
        let big = Int.max / 4
        func event(_ id: Int, _ input: Int, _ output: Int, days: Int = 0) -> String {
            let stamp = formatter.string(from: now - Double(days * 86400))
            return #"{"type":"token_usage_record","timestamp":"\#(stamp)","payload":{"response_id":"sample-\#(id)","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"# + "\n"
        }
        let initial = event(0, 7, 4)
        let counter = (1...5).map { event($0, big, 0) }.joined()
        let fields = (1...3).map { event($0, big, big) }.joined()
        let days = (1...3).map { event($0, big, big, days: $0) }.joined()
        for (name, corrupt) in [("field", counter), ("sum", fields), ("history", days)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let logs = root.appendingPathComponent("archived_sessions")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let history = root.appendingPathComponent("history.json")
            let file = logs.appendingPathComponent("rollout-sample.jsonl")
            let cfg = Config.Tokens(claude: "", codex: root.path, gemini: "", muse: "", history: history.path)
            let scanner = TokenScanner(cfg)
            try Data(initial.utf8).write(to: file)
            let before = await scanner.refresh(now: now, save: true)
            XCTAssertEqual(before.allTime, 11)
            let snapshot = try Data(contentsOf: history)
            try Data((initial + corrupt).utf8).write(to: file, options: .atomic)
            let bad = await scanner.refresh(now: now + 610, save: true)
            XCTAssertEqual(bad.allTime, 11, name)
            XCTAssertNotNil(bad.scanWarning, name)
            XCTAssertNil(bad.report(at: now + 610), name)
            let unchanged = await scanner.refresh(now: now + 615, save: true)
            XCTAssertNil(unchanged.report(at: now + 615), name)
            XCTAssertEqual(unchanged.days, before.days, name)
            XCTAssertNotNil(unchanged.scanWarning, name)
            XCTAssertEqual(try Data(contentsOf: history), snapshot, name)
            let csv = UsageComparison.header + "\n" + LocalDay.key(LocalDay.of(now, zone: .gmt)) + ",7,0,4,11"
            let comparison = try await UsageComparison(source: "codex", zone: "UTC").compare(Data(csv.utf8), config: cfg)
            XCTAssertEqual(comparison.status, 3, name)
            try Data((initial + event(9, 2, 1)).utf8).write(to: file, options: .atomic)
            let repaired = await scanner.refresh(now: now + 620, save: true)
            XCTAssertEqual(repaired.report(at: now + 620)?.today, 14, name)
            XCTAssertNil(repaired.scanWarning, name)
        }
    }

    func testUnrepresentableSavedLifetimeIsPreservedForRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("history.json")
        let original = #"{"days":{"2024-02-29":{"claude":{"input":\#(Int.max)}},"2024-03-01":{"codex":{"output":1}}}}"#
        try Data(original.utf8).write(to: file)
        let scanner = TokenScanner(.init(claude: "", codex: "", gemini: "", muse: "", history: file.path))
        let result = await scanner.refresh(save: true)
        XCTAssertEqual(result.allTime, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data(original.utf8))
    }
}
