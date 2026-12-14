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
