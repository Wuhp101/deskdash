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

extension PhoneSettingsTests {
    func testConcurrentFieldsAndClockResolution() throws {
        let base = PhoneSettings()
        let now = Date(timeIntervalSince1970: 1_800_000_000.123)
        let a = base.editing(by: "Phone", at: now) { $0.sound = true; $0.seconds = 30 }
        let b = base.editing(by: "Mac", at: now) { $0.order = ["tokens"]; $0.seconds = 8 }
        let c = base.editing(by: "Tablet", at: now + 0.1) { $0.language = "ja" }
        let ab = try XCTUnwrap(PhoneSettings.newer(a, b))
        XCTAssertEqual(ab, PhoneSettings.newer(b, a))
        XCTAssertTrue(ab.sound)
        XCTAssertEqual(ab.order, ["tokens"])
        XCTAssertTrue([8, 30].contains(ab.seconds))
        let abc = try XCTUnwrap(PhoneSettings.newer(ab, c))
        XCTAssertEqual(abc, PhoneSettings.newer(a, PhoneSettings.newer(b, c)))
        XCTAssertEqual(abc, PhoneSettings.newer(abc, b))
        XCTAssertEqual(abc.language, "ja")
        let reset = abc.editing(by: "Mac", at: now - 60) { $0.sound = false; $0.seconds = 15 }
        let (encoder, decoder) = PhoneSettings.coder()
        let persisted = try decoder.decode(PhoneSettings.self, from: encoder.encode(reset))
        XCTAssertEqual(persisted, reset)
        XCTAssertEqual(PhoneSettings.newer(a, persisted), reset)
        XCTAssertFalse(persisted.sound)
        XCTAssertEqual(persisted.seconds, 15)
        XCTAssertEqual(reset.editing(by: "Phone") { $0.seconds = 15 }, reset)
    }

    func testQueuedWritesMergeRegardlessOfDeliveryOrder() throws {
        var base = PhoneSettings()
        base.changed = Date(timeIntervalSince1970: 1_800_000_000)
        base.night = "23:00-06:00"
        let a = base.editing(by: "Mac", at: base.changed + 1) { $0.turns = false }
        let b = base.editing(by: "Phone", at: base.changed + 2) { $0.hidden = ["studio"] }
        let c = b.editing(by: "Phone", at: base.changed + 2.1) { $0.keepAwake = false }
        for order in [[a, b, c], [c, b, a], [b, a, c], [c, a, b]] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            try base.write(to: folder)
            for item in order { try item.write(to: folder) }
            let saved = try XCTUnwrap(PhoneSettings.read(from: folder))
            XCTAssertFalse(saved.turns)
            XCTAssertFalse(saved.keepAwake)
            XCTAssertEqual(saved.hidden, ["studio"])
            XCTAssertEqual(saved.night, base.night)
            XCTAssertEqual(saved.changedBy, "Phone")
            XCTAssertEqual(saved, PhoneSettings.newer(a, c))
            let bad = Data("{".utf8)
            try bad.write(to: PhoneSettings.url(in: folder))
            XCTAssertThrowsError(try a.write(to: folder))
            XCTAssertEqual(try Data(contentsOf: PhoneSettings.url(in: folder)), bad)
        }
    }
}

extension PhoneSettingsTests {
    func testBoardSourceDoesNotSubstituteAnotherMac() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = RemoteStatus(id: "b", name: "Example B", written: now)
        let late = RemoteStatus(id: "a", name: "Example A", written: now - 500)
        let forgotten = RemoteStatus(id: "c", name: "Example C", written: now - RemoteStatus.forgetAfter)
        for (pin, hidden, expected) in [
            ("", [String](), "b" as String?), ("a", [], "a"), ("c", [], nil), ("missing", [], nil),
            ("a", ["a"], nil), ("", ["b"], "a"), ("", ["a", "b"], nil)
        ] {
            var settings = PhoneSettings()
            settings.boardSource = pin
            settings.hidden = hidden
            XCTAssertEqual(settings.boardMac(in: [late, recent, forgotten], at: now)?.id, expected)
        }
    }

    func testLegacyPhoneCannotResetBoardOnNewerDevice() throws {
        let board = PhoneSettings().editing(by: "Mac", at: Date(timeIntervalSince1970: 1_800_000_000)) {
            $0.boardEnabled = true
            $0.boardCards = [.battery, .clock]
            $0.boardSource = "studio"
            $0.portraitColumns = 1
        }
        let legacy = try PhoneSettings.coder().1.decode(PhoneSettings.self, from:
            Data(#"{"changed":"2030-01-02T03:04:05Z","changedBy":"Phone","sound":true}"#.utf8))
        let updated = try XCTUnwrap(PhoneSettings.newer(board, legacy))
        XCTAssertEqual(updated, PhoneSettings.newer(legacy, board))
        XCTAssertTrue(updated.sound)
        XCTAssertTrue(updated.boardEnabled)
        XCTAssertEqual(updated.boardSource, "studio")
        XCTAssertEqual(updated.boardCards, [.battery, .clock])
        XCTAssertEqual(updated.portraitColumns, 1)
    }

    func testBoardColumnsAndImport() throws {
        var s = PhoneSettings()
        s.landscapeColumns = 3
        for (wide, override, width, large, expected) in [
            (false, 0, 360.0, false, 2), (true, 0, 600, false, 3), (true, 0, 330, false, 2),
            (false, 1, 390, false, 1), (true, 2, 580, false, 2), (true, 3, 600, true, 1),
            (false, 2, 255, false, 1)
        ] {
            XCTAssertEqual(s.boardColumns(wide: wide, override: override, width: width, accessible: large), expected)
        }
        let board = WidgetBoard(name: "sample-private", size: .large, tiles: [
            BoardTile("cpu"), BoardTile("ticker", .unit, "sample-private"),
            BoardTile("meter", .unit, "sample-private"), BoardTile("memory"), BoardTile("cpu")
        ])
        let mac = s.editing(by: "Mac") {
            $0.boardCards = ReportCard.imported(board)
            $0.boardEnabled = true
        }
        let phone = s.editing(by: "Phone") { $0.portraitColumns = 1; $0.boardSource = "studio" }
        let merged = try XCTUnwrap(PhoneSettings.newer(mac, phone))
        XCTAssertEqual(merged.boardCards, [.cpu, .memory])
        XCTAssertTrue(merged.boardEnabled)
        XCTAssertEqual(merged.portraitColumns, 1)
        XCTAssertEqual(merged.boardSource, "studio")
        let (encoder, decoder) = PhoneSettings.coder()
        let data = try encoder.encode(merged)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sample-private"))
        XCTAssertEqual(try decoder.decode(PhoneSettings.self, from: data), merged)
        for (raw, expected) in [
            (#"{"boardCards":["cpu","unknown","clock","cpu"]}"#, [ReportCard.cpu, .clock]),
            (#"{"boardCards":[]}"#, []), ("{}", ReportCard.standard)
        ] {
            XCTAssertEqual(try decoder.decode(PhoneSettings.self, from: Data(raw.utf8)).boardCards, expected)
        }
    }
}

extension PhoneSettingsTests {
    func testBoardHistoryRespectsOtherEditorsAndUnrelatedPreferences() {
        var history = ReportHistory()
        let original = PhoneSettings()
        let first = original.editing(by: "phone") { settings in
            history.record(&settings) {
                $0.boardSource = "lab"
                $0.boardCards = [.cpu]
                $0[limit: .cpu] = 90
            }
        }
        let unrelated = first.editing(by: "desktop") { $0.sound = true }
        let undone = unrelated.editing(by: "phone") { history.step(&$0, redo: false) }
        XCTAssertEqual(undone.boardCards, original.boardCards)
        XCTAssertTrue(undone.sound)
        XCTAssertEqual(undone[limit: .cpu], 0)
        XCTAssertEqual(PhoneSettings.newer(first, undone), undone)
        var restored = undone.editing(by: "phone") { history.step(&$0, redo: true) }
        XCTAssertEqual(restored.boardCards, [.cpu])
        XCTAssertEqual(restored[limit: .cpu], 90)
        XCTAssertTrue(restored.sound)
        restored.boardSource = "studio"
        XCTAssertFalse(history.available(restored, redo: false))
        history.step(&restored, redo: false)
        XCTAssertEqual(restored.boardSource, "studio")
        history.record(&restored) { $0.boardEnabled = true }
        history.step(&restored, redo: false)
        XCTAssertFalse(history.available(restored, redo: false))
        XCTAssertTrue(history.available(restored, redo: true))
        history.record(&restored) { $0.boardCards = [] }
        XCTAssertFalse(history.available(restored, redo: true))
        XCTAssertEqual(restored.boardSource, "studio")
    }

    func testBoardHistoryBoundedAndNoOp() {
        var history = ReportHistory()
        var settings = PhoneSettings()
        for i in 1...35 {
            history.record(&settings) { $0.boardSource = String(i) }
            history.record(&settings) { _ in }
        }
        for _ in 1...35 { history.step(&settings, redo: false) }
        XCTAssertEqual(settings.boardSource, "5")
        XCTAssertFalse(history.available(settings, redo: false))
    }
}
