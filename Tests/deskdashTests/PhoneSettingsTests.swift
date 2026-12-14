import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for the iPhone's settings in the shared folder (Sources/deskdash/PhoneSettings.swift;
// docs/iphone.md): the pages shown from any order, the night hours, files from an older or newer side, and which of
// two changes wins. Every value here is made up.

final class PhoneSettingsTests: XCTestCase {
    func testSharedFileBoundaries() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for count in [0, 1, RemoteFolder.maxBytes, RemoteFolder.maxBytes + 1] {
            let url = root.appendingPathComponent("sample-\(count).json")
            let data = Data(repeating: 65, count: count)
            try data.write(to: url)
            if count <= RemoteFolder.maxBytes {
                XCTAssertEqual(try RemoteFolder.contents(url), data)
            } else {
                XCTAssertThrowsError(try RemoteFolder.contents(url))
            }
        }
        let link = root.appendingPathComponent("linked.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("sample-1.json"))
        XCTAssertThrowsError(try RemoteFolder.contents(link))
        XCTAssertThrowsError(try RemoteFolder.contents(root))
    }

    func testOversizedPublicationPreservesPreviousSample() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = PhoneSettings()
        try original.write(to: root)
        var next = original
        next.changed = Date(timeIntervalSince1970: 1800000000)
        next.changedBy = String(repeating: "x", count: RemoteFolder.maxBytes)
        XCTAssertThrowsError(try next.write(to: root))
        XCTAssertEqual(PhoneSettings.read(from: root), original)
        let report = RemoteStatus(id: "sample", name: next.changedBy, written: next.changed)
        for route in [RemoteStatus.PhoneDelivery.direct, .relayed] {
            XCTAssertThrowsError(try report.encodedReport(delivery: route))
        }
    }

    func testNoSettingsOrReceiptsThroughLinks() throws {
        let fm = FileManager.default
        for linkDirectory in [true, false] {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let other = root.appendingPathComponent("other")
            let shared = root.appendingPathComponent("shared")
            try fm.createDirectory(at: shared, withIntermediateDirectories: true)
            let settings = PhoneSettings()
            try settings.write(to: other)
            let receipt = PhoneSeen(read: Date(timeIntervalSince1970: 1800000000), macs: 2)
            try receipt.write(to: other)
            let dir = PhoneSettings.url(in: shared).deletingLastPathComponent()
            if linkDirectory {
                try fm.createSymbolicLink(at: dir, withDestinationURL: PhoneSettings.url(in: other).deletingLastPathComponent())
            } else {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for file in [PhoneSettings.url(in: shared), PhoneSeen.url(in: shared)] {
                    try fm.createSymbolicLink(at: file, withDestinationURL: PhoneSettings.url(in: other)
                        .deletingLastPathComponent().appendingPathComponent(file.lastPathComponent))
                }
            }
            XCTAssertNil(PhoneSettings.read(from: shared))
            XCTAssertNil(PhoneSeen.read(from: shared))
            XCTAssertThrowsError(try settings.write(to: shared))
            XCTAssertThrowsError(try receipt.write(to: shared))
            XCTAssertEqual(PhoneSeen.read(from: other), receipt)
            XCTAssertEqual(PhoneSettings.read(from: other), settings)
        }
    }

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
    func testIndependentVisibilityAcrossOfflineDevices() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let base = PhoneSettings().editing(by: "Mac", at: now) { $0.hidden = ["a", "b"] }
        let phone = base.editing(by: "Phone", at: now + 1) { $0.hidden = ["b", "c"] }
        let tablet = base.editing(by: "Tablet", at: now + 1) { $0.hidden = ["a", "d"] }
        let mac = base.editing(by: "Mac", at: now + 2) { $0.hidden.append("e") }
        let restored = phone.editing(by: "Phone", at: now + 3) { $0.hidden.removeAll { $0 == "c" } }
        for order in [[phone, tablet, mac], [mac, tablet, phone], [tablet, mac, phone]] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            for item in order { try item.write(to: folder) }
            let merged = try XCTUnwrap(PhoneSettings.read(from: folder))
            XCTAssertEqual(merged.hidden, ["c", "d", "e"])
            XCTAssertEqual(merged, PhoneSettings.newer(merged, base))
            XCTAssertEqual(merged, PhoneSettings.newer(mac, PhoneSettings.newer(tablet, phone)))
            try restored.write(to: folder)
            for old in order { try old.write(to: folder) }
            XCTAssertEqual(PhoneSettings.read(from: folder)?.hidden, ["d", "e"])
        }
    }

    func testLegacyVisibilityBaselineAndRestoration() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var old = PhoneSettings()
        old.hidden = ["example-a"]
        old.changed = now
        let phone = old.editing(by: "Phone", at: now + 2) { $0.hidden = [] }
        let mac = old.editing(by: "Mac", at: now + 3) { $0.hidden.append("example-b") }
        let restored = try XCTUnwrap(PhoneSettings.newer(phone, mac))
        XCTAssertEqual(restored.hidden, ["example-b"])
        let payload = try PhoneSettings.coder().0.encode(restored)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("example-a"))
        for (offset, expected) in [(1.0, ["example-b", "example-c"]), (4.0, ["example-c"])] {
            old.changed = now + offset
            old.hidden = ["example-c"]
            let merged = try XCTUnwrap(PhoneSettings.newer(old, restored))
            XCTAssertEqual(merged.hidden, expected)
            XCTAssertEqual(merged, PhoneSettings.newer(restored, old))
            XCTAssertEqual(merged, PhoneSettings.newer(merged, phone))
        }
    }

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

    func testSettingsWaitForCurrentCloudCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = PhoneSettings.url(in: folder)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let base = PhoneSettings()
        let local = base.editing(by: "Mac") { $0.turns = false }
        let remote = base.editing(by: "Phone") { $0.hidden = ["studio"] }
        try Data().write(to: placeholder)
        XCTAssertThrowsError(try local.write(to: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.moveItem(at: placeholder, to: folder.appendingPathComponent("resolved"))
        try base.write(to: folder)
        let before = try Data(contentsOf: url)
        for state in [URLUbiquitousItemDownloadingStatus.downloaded, .notDownloaded] {
            XCTAssertThrowsError(try local.write(to: folder, status: { _, _ in state }))
            XCTAssertEqual(try Data(contentsOf: url), before)
        }
        try remote.write(to: folder)
        let saved = try local.write(to: folder, status: { _, _ in .current })
        XCTAssertFalse(saved.turns)
        XCTAssertEqual(saved.hidden, ["studio"])
        XCTAssertEqual(PhoneSettings.read(from: folder), saved)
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

extension PhoneSettingsTests {
    func testOfflineCardMembershipAcrossReorderAndDelayedWrites() throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let start = PhoneSettings().editing(by: "Mac", at: time) {
            $0.boardEnabled = true
            $0.boardCards = [.cpu, .memory, .agents]
        }
        let phone = start.editing(by: "Phone", at: time + 1) {
            $0.boardCards = [.cpu, .agents, .battery]
            $0[fullWidth: .battery] = true
        }
        let tablet = start.editing(by: "Tablet", at: time + 2) {
            $0.boardCards = [.clock, .cpu, .memory, .agents]
        }
        let mac = start.editing(by: "Mac", at: time + 3) {
            $0.boardCards = [.agents, .cpu, .memory]
            $0.portraitColumns = 1
        }
        let expected = try XCTUnwrap(PhoneSettings.newer(PhoneSettings.newer(phone, tablet), mac))
        XCTAssertEqual(expected.boardCards, [.agents, .cpu, .battery, .clock])
        XCTAssertTrue(expected[fullWidth: .battery])
        XCTAssertEqual(expected.portraitColumns, 1)
        for order in [[mac, phone, tablet], [tablet, mac, phone], [phone, tablet, mac],
                      [phone, mac, tablet], [tablet, phone, mac], [mac, tablet, phone]] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            for item in order + [start] { try item.write(to: folder) }
            let joined = try XCTUnwrap(PhoneSettings.read(from: folder))
            XCTAssertEqual(joined, expected)
            let reset = joined.editing(by: "Phone", at: time + 4) { $0.boardCards = [] }
            let restored = reset.editing(by: "Tablet", at: time + 5) { $0.boardCards = [.memory] }
            for delayed in order + [expected, start] {
                XCTAssertEqual(PhoneSettings.newer(reset, delayed), reset)
                XCTAssertEqual(PhoneSettings.newer(delayed, restored), restored)
            }
        }
    }
}

extension PhoneSettingsTests {
    func testCardOrderSurvivesMixedVersionRoundTrips() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let (encoder, decoder) = PhoneSettings.coder()
        let seed = PhoneSettings().editing(by: "Mac", at: t) { $0.boardCards = [.clock, .battery, .cpu] }
        // Simulate the previous board editor, which only stamped boardCards.
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(seed)) as? [String: Any])
        let stamps = try XCTUnwrap(file["revisions"] as? [String: Any])
        file["revisions"] = stamps.filter { !$0.key.hasPrefix("included.") }
        let old = try decoder.decode(PhoneSettings.self, from: JSONSerialization.data(withJSONObject: file))
        let remove = old.editing(by: "Mac", at: t + 1) { $0.boardCards.removeAll { $0 == .battery } }
        let add = old.editing(by: "Phone", at: t + 2) { $0.boardCards.append(.network) }
        let reordered = old.editing(by: "Tablet", at: t + 3) { $0.boardCards = [.cpu, .clock, .battery] }
        let merged = try XCTUnwrap(PhoneSettings.newer(remove, add))
        XCTAssertEqual(merged.boardCards, [.clock, .cpu, .network])
        let roundTrip = try decoder.decode(PhoneSettings.self, from: encoder.encode(merged))
        XCTAssertEqual(roundTrip, merged)
        let unrelated = roundTrip.editing(by: "Mac", at: t + 4) { $0.language = "ja" }
        let final = try XCTUnwrap(PhoneSettings.newer(unrelated, reordered))
        XCTAssertEqual(final.boardCards, [.cpu, .clock, .network])
        XCTAssertEqual(final.language, "ja")
        XCTAssertEqual(PhoneSettings.newer(final, old), final)
        let moved = final.editing(by: "Phone", at: t + 5) { $0.boardCards = [.network, .clock, .cpu] }
        XCTAssertEqual(PhoneSettings.newer(moved, final), moved)
        XCTAssertEqual(try decoder.decode(PhoneSettings.self, from: encoder.encode(moved)), moved)
    }
}

#if os(macOS)
extension PhoneSettingsTests {
    func testMacDraftRecoveryIsBoundToOriginalDirectory() throws {
        let fm = FileManager.default
        for placeholder in [true, false] {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let folder = root.appendingPathComponent("cloud")
            let url = PhoneSettings.url(in: folder)
            let directory = url.deletingLastPathComponent()
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let blocked = placeholder ? directory.appendingPathComponent(".phone.json.icloud") : url
            let bad = Data("{".utf8)
            try bad.write(to: blocked)
            let draft = try XCTUnwrap(PhoneSettingsDraft(folder: folder, state: root))
            let a = PhoneSettings().editing(by: "A") { $0.turns = false }
            let b = PhoneSettings().editing(by: "B") { $0.sound = true }
            XCTAssertThrowsError(try draft.save(a))
            XCTAssertThrowsError(try draft.save(b))
            XCTAssertEqual(try Data(contentsOf: blocked), bad)
            let moved = root.appendingPathComponent("original")
            try fm.moveItem(at: folder, to: moved)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertNil(PhoneSettingsDraft(folder: folder, state: root)?.read())
            XCTAssertNil(PhoneSettingsDraft(folder: moved, state: root)?.read())
            XCTAssertThrowsError(try draft.save(a))
            XCTAssertFalse(fm.fileExists(atPath: url.path))
            try fm.moveItem(at: folder, to: root.appendingPathComponent("replacement"))
            try fm.moveItem(at: moved, to: folder)
            try fm.moveItem(at: blocked, to: root.appendingPathComponent("prior"))
            try PhoneSettings().editing(by: "C") { $0.hidden = ["sample"] }.write(to: folder)
            let restored = try XCTUnwrap(PhoneSettingsDraft(folder: folder, state: root))
            let result = try restored.save(XCTUnwrap(restored.read()))
            XCTAssertTrue(result.sound)
            XCTAssertFalse(result.turns)
            XCTAssertEqual(result.hidden, ["sample"])
            XCTAssertNil(draft.read())
        }
    }
}
#endif
