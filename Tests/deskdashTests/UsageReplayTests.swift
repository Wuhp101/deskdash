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
