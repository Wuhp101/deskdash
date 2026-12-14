import XCTest
@testable import deskdash

final class WatchSnapshotTests: XCTestCase {
    func testRedactionAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = RemoteStatus(id: "private-id", name: "Example", written: now, agents: .init(waiting: 4))
        let slow = RemoteStatus(id: "second", name: "Sample", written: now, every: 600)
        var duplicate = fresh
        duplicate.written = now - 500
        let snapshot = WatchSnapshot(visible: [fresh, duplicate, slow], at: now)
        let data = try JSONEncoder().encode(snapshot)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
        XCTAssertEqual(Array(object.keys), ["samples"])
        for row in try XCTUnwrap(object["samples"]) {
            XCTAssertTrue(Set(row.keys).isSubset(of: ["written", "every"]))
        }
        let received = try JSONDecoder().decode(WatchSnapshot.self, from: data)
        let cases: [(Double, WatchSnapshot.Counts)] = [
            (-121, .init(skew: 2)), (300, .init(recent: 2)), (301, .init(recent: 1, delayed: 1)),
            (720, .init(recent: 1, delayed: 1)), (721, .init(delayed: 2)), (901, .init(delayed: 1, old: 1)),
            (1321, .init(old: 2)), (RemoteStatus.forgetAfter + 1, .init())
        ]
        for (delay, expected) in cases {
            XCTAssertEqual(received.counts(at: now + delay), expected, "delay: \(delay)")
        }
        duplicate.written = now + 121
        XCTAssertEqual(WatchSnapshot(visible: [duplicate, fresh], at: now).counts(at: now), .init(recent: 1))
        XCTAssertEqual(WatchSnapshot(visible: [], at: now).counts(at: now).total, 0)
    }
}

extension WatchSnapshotTests {
    func testPairedContextReplacement() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let scope = PhoneReportScope(generation: Data([1]), demo: false)
        let next = PhoneReportScope(generation: Data([2]), demo: false)
        let demo = PhoneReportScope(generation: Data([1]), demo: true)
        let visible = RemoteStatus(id: "one", name: "First", written: now)
        let hidden = RemoteStatus(id: "two", name: "Second", written: now - 450)
        let cases: [(PhoneReportScope?, PhoneReportScope, [String], WatchSnapshot.Counts)] = [
            (scope, scope, [], .init(recent: 1, delayed: 1)),
            (scope, scope, ["two"], .init(recent: 1)),
            (scope, scope, ["one", "two"], .init()),
            (scope, next, [], .init()), (nil, scope, [], .init()),
            (scope, demo, [], .init()), (demo, demo, [], .init()),
            (next, next, ["one"], .init(delayed: 1))
        ]
        for (source, active, hiddenIDs, expected) in cases {
            let snapshot = WatchSnapshot.reports([visible, hidden], from: source, active: active,
                                                 hidden: hiddenIDs, at: now)
            let received = WatchSnapshot.receive(snapshot.payload)
            XCTAssertEqual(received.counts(at: now), expected)
            XCTAssertEqual(received.payload, snapshot.payload)
        }
        for invalid in [nil, Data(), Data("{}".utf8), Data(repeating: 0, count: 50_000)] {
            XCTAssertEqual(WatchSnapshot.receive(invalid).counts(at: now).total, 0)
        }
    }
}
