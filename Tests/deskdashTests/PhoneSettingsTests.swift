import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for the iPhone's settings in the shared folder (Sources/deskdash/PhoneSettings.swift;
// docs/iphone.md): the pages shown from any order, the night hours, files from an older or newer side, and which of
// two changes wins. Every value here is made up.

final class PhoneSettingsTests: XCTestCase {
    func testShownPages() {
        let cases: [(order: [String], off: [String], shown: [String], line: UInt)] = [
            (PhoneSettings.allPages, [], ["overview", "agents", "limits", "tokens", "macs"], #line),
            (["tokens", "overview"], [], ["tokens", "overview", "agents", "limits", "macs"], #line),  // missing: at the end
            (["macs", "macs", "agents"], [], ["macs", "agents", "overview", "limits", "tokens"], #line),  // once each
            (["weather", "agents"], [], ["agents", "overview", "limits", "tokens", "macs"], #line),  // unknown: dropped
            (PhoneSettings.allPages, ["agents", "macs"], ["overview", "limits", "tokens"], #line),
            ([], PhoneSettings.allPages, [], #line),
        ]
        for c in cases {
            var s = PhoneSettings()
            (s.order, s.off) = (c.order, c.off)
            XCTAssertEqual(s.shown, c.shown, line: c.line)
            XCTAssertEqual(Set(s.ordered), Set(PhoneSettings.allPages), line: c.line)
        }
    }

    func testNight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ h: Int, _ m: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: h, minute: m))! }
        let cases: [(night: String, h: Int, m: Int, dim: Bool, line: UInt)] = [
            ("", 23, 0, false, #line),
            ("22:00-07:00", 23, 0, true, #line),
            ("22:00-07:00", 2, 30, true, #line),
            ("22:00-07:00", 7, 0, false, #line),  // the end is not in it
            ("22:00-07:00", 21, 59, false, #line),
            ("22:00-07:00", 22, 0, true, #line),
            ("13:00-14:30", 14, 0, true, #line),  // within a day
            ("13:00-14:30", 15, 0, false, #line),
            ("22:00", 23, 0, false, #line),  // not a window
            ("25:00-07:00", 23, 0, false, #line),
            ("08:00-08:00", 8, 0, false, #line),
            (" 22:00 - 07:00 ", 23, 0, true, #line),
        ]
        for c in cases {
            var s = PhoneSettings()
            s.night = c.night
            XCTAssertEqual(s.isNight(at: at(c.h, c.m), calendar: calendar), c.dim, "\(c.night) at \(c.h):\(c.m)", line: c.line)
        }
    }

    func testDecoding() throws {
        let decoder = PhoneSettings.coder().1
        let cases: [(json: String, check: (PhoneSettings) -> Bool, line: UInt)] = [
            ("{}", { $0 == PhoneSettings() }, #line),
            (#"{"seconds": 20, "hidden": ["abc"]}"#, { $0.seconds == 20 && $0.hidden == ["abc"] && $0.turns }, #line),
            (#"{"seconds": 1}"#, { $0.seconds == 5 }, #line),  // held to 5...300
            (#"{"seconds": 9999}"#, { $0.seconds == 300 }, #line),
            (#"{"turns": "yes", "sound": true}"#, { $0.turns && $0.sound }, #line),  // misshapen: the default
            (#"{"changed": "2026-12-12T10:00:00Z", "changedBy": "iPhone", "aNewerSetting": 1}"#,
             { $0.changedBy == "iPhone" && $0.changed == Date(timeIntervalSince1970: 1_797_069_600) }, #line),
        ]
        for c in cases {
            let s = try decoder.decode(PhoneSettings.self, from: Data(c.json.utf8))
            XCTAssertTrue(c.check(s), c.json, line: c.line)
        }
    }

    func testNewerWins() {
        var a = PhoneSettings()
        a.changed = Date(timeIntervalSince1970: 100)
        a.seconds = 10
        var b = PhoneSettings()
        b.changed = Date(timeIntervalSince1970: 200)
        b.seconds = 20
        XCTAssertEqual(PhoneSettings.newer(a, b)?.seconds, 20)
        XCTAssertEqual(PhoneSettings.newer(b, a)?.seconds, 20)
        XCTAssertEqual(PhoneSettings.newer(nil, a)?.seconds, 10)
        XCTAssertEqual(PhoneSettings.newer(a, nil)?.seconds, 10)
        XCTAssertNil(PhoneSettings.newer(nil, nil))
    }

    func testRoundTripThroughAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var s = PhoneSettings()
        s.changed = Date(timeIntervalSince1970: 1_797_069_600)
        s.order = ["tokens", "overview"]
        s.night = "22:00-07:00"
        try s.write(to: folder)
        XCTAssertEqual(PhoneSettings.read(from: folder), s)
        // The Macs' readers do not take the settings folder for a Mac.
        let scan = RemoteFolder.scan(folder, ownID: nil, download: false)
        XCTAssertTrue(scan.macs.isEmpty && scan.problems.isEmpty && scan.downloading.isEmpty)
    }
}
