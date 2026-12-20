import Foundation
import XCTest
@testable import deskdash

/// RemoteFolder.phoneFolder: the deskdash iPhone app's own iCloud folder, as macOS keeps it in ~/Library/Mobile Documents.
final class PhoneFolderTests: XCTestCase {
    func testPhoneAndPadReceiptsAreIndependent() throws {
        for first in PhoneSeen.Reader.allCases {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let other: PhoneSeen.Reader = first == .phone ? .pad : .phone
            let a = PhoneSeen(read: Date(timeIntervalSince1970: 1800000000), macs: 1)
            let b = PhoneSeen(read: a.read + 60, macs: 3)
            try a.write(to: folder, reader: first)
            XCTAssertNil(PhoneSeen.read(from: folder, reader: other))
            try b.write(to: folder, reader: other)
            XCTAssertEqual(PhoneSeen.read(from: folder, reader: first), a)
            XCTAssertEqual(PhoneSeen.read(from: folder, reader: other), b)
            XCTAssertEqual(PhoneSeen.read(from: folder), first == .phone ? a : b)
            XCTAssertEqual(PhoneSeen.url(in: folder).lastPathComponent, "phone-seen.json")
        }
    }

    func testReceiptDownloadRecovery() throws {
        for reader in PhoneSeen.Reader.allCases {
            for mode in ["current", "downloaded", "notDownloaded", "changedDuringRead", "placeholder", "missing", "link"] {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let file = PhoneSeen.url(in: folder, reader: reader)
                let marker = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
                let receipt = PhoneSeen(read: Date(timeIntervalSince1970: 1800000000), macs: 2)
                if mode != "missing" { try receipt.write(to: folder, reader: reader) }
                if mode == "placeholder" { try Data().write(to: marker) }
                if mode == "link" { try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: file) }
                var checks = 0
                var requests = 0
                let result = PhoneSeen.inspect(from: folder, reader: reader, request: { url, placeholder in
                    requests += 1
                    XCTAssertEqual(url, file)
                    XCTAssertEqual(placeholder, mode == "placeholder" ? marker : nil)
                }, status: { _, _ in
                    checks += 1
                    if mode == "notDownloaded" { return .notDownloaded }
                    if mode == "downloaded" || (mode == "changedDuringRead" && checks > 1) { return .downloaded }
                    return .current
                })
                let pending = ["downloaded", "notDownloaded", "changedDuringRead", "placeholder"].contains(mode)
                XCTAssertEqual(result.pending, pending, mode)
                XCTAssertEqual(requests, pending ? 1 : 0, mode)
                XCTAssertEqual(result.receipt, mode == "current" ? receipt : nil, mode)
                if mode == "placeholder" { try FileManager.default.moveItem(at: marker, to: folder.appendingPathComponent("resolved")) }
                if pending { XCTAssertEqual(PhoneSeen.read(from: folder, reader: reader), receipt, mode) }
            }
        }
    }

    func testPublicationRecovery() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        for (failed, resumed, seconds, expected) in [
            (false, false, 299, false), (false, false, 300, true),
            (true, false, 59, false), (true, false, 60, true),
            (false, true, 1, true), (false, false, -1, true)
        ] {
            var schedule = PublicationSchedule()
            schedule.record(at: t, every: 300, retry: failed)
            if resumed { schedule.resume() }
            XCTAssertEqual(schedule.due(at: t + Double(seconds), every: 300), expected)
            schedule.record(at: t, every: 300, retry: false)
            XCTAssertFalse(schedule.due(at: t + 60, every: 300))
        }
    }

    func testPowerChangeKeepsEarlierHeartbeatDeadline() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for (before, after, due) in [(60.0, 300.0, 60.0), (300, 60, 60), (300, 300, 300), (60, 60, 60)] {
            var schedule = PublicationSchedule()
            schedule.record(at: start, every: before, retry: false)
            XCTAssertFalse(schedule.due(at: start + due - 1, every: after))
            XCTAssertTrue(schedule.due(at: start + due, every: after))
            schedule.record(at: start + due, every: after, retry: false)
            XCTAssertFalse(schedule.due(at: start + due + after - 1, every: after))
            XCTAssertTrue(schedule.due(at: start + due + after, every: after))
        }

        // Two unchanged minute checks skipped writing. Locking now used to
        // delay the next write until second 420, past the 300-second expiry.
        var schedule = PublicationSchedule()
        let status = RemoteStatus(id: "sample", name: "Sample", written: start, every: 60)
        for second in [0.0, 60, 120] {
            schedule.record(at: start + second, every: 60, retry: false)
        }
        XCTAssertTrue(schedule.due(at: start + 180, every: 300))
        XCTAssertFalse(status.offline(at: start + 180 + 120))
        var slower = status
        slower.every = 300
        XCTAssertFalse(status.sameAs(slower))
    }

    func testDeliveryIsSpecificToEachCopy() throws {
        var status = RemoteStatus(id: "sample", name: "Sample", written: Date(timeIntervalSince1970: 1800000000))
        for route: RemoteStatus.PhoneDelivery? in [nil, .direct, .relayed, nil, .direct] {
            let data = try status.encodedReport(delivery: route)
            status = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
            XCTAssertEqual(status.phoneDelivery, route)
            XCTAssertEqual(status.written.timeIntervalSince1970, 1800000000)
        }
    }

    func testRelayRunsBetweenFiveMinutePublications() {
        var schedule = RelaySchedule()
        let start = Date(timeIntervalSince1970: 1800000000)
        for (second, expected, finish) in [(0,true,true), (59,false,false), (60,true,false),
                                            (120,false,true), (121,true,true), (181,true,true),
                                            (241,true,true), (300,false,false), (301,true,true), (-1,true,true)] {
            XCTAssertEqual(schedule.begin(at: start + Double(second)), expected, "second \(second)")
            if finish { schedule.finish() }
        }
    }

    func testFindsTheIPhonesFolder() throws {
        let previous = ProcessInfo.processInfo.environment["DESKDASH_PHONE_BUNDLE_ID"]
        setenv("DESKDASH_PHONE_BUNDLE_ID", "com.example.deskdash", 1)
        defer {
            if let previous { setenv("DESKDASH_PHONE_BUNDLE_ID", previous, 1) }
            else { unsetenv("DESKDASH_PHONE_BUNDLE_ID") }
        }
        // (folders in Mobile Documents, each with Documents inside unless it ends in "!", what is found)
        let cases: [([String], String?)] = [
            ([], nil),
            (["com~apple~CloudDocs", "iCloud~com~example~notes"], nil),
            (["iCloud~com~example~deskdash"], "iCloud~com~example~deskdash"),
            (["iCloud~a~deskdash!", "iCloud~b~deskdash", "com~apple~CloudDocs"], nil),
            (["iCloud~com~example~deskdash!"], nil),  // no Documents yet: the iPhone has not used it
            (["iCloud~com~example~deskdashx", "iCloud~org~other~deskdash"], nil),
            (["iCloud~b~deskdash", "iCloud~a~deskdash"], nil),
            (["iCloud~a~deskdash", "iCloud~com~example~deskdash"], "iCloud~com~example~deskdash"),
            (["iCloud~com~example~deskdash!", "iCloud~other~deskdash"], nil),
        ]
        for (folders, expected) in cases {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("phone-folder-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: home) }
            let root = home.appendingPathComponent("Library/Mobile Documents")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for name in folders {
                let bare = name.hasSuffix("!")
                let dir = root.appendingPathComponent(bare ? String(name.dropLast()) : name)
                try FileManager.default.createDirectory(at: bare ? dir : dir.appendingPathComponent("Documents"),
                                                        withIntermediateDirectories: true)
            }
            setenv("DESKDASH_HOME", home.path, 1)
            defer { unsetenv("DESKDASH_HOME") }
            XCTAssertEqual(RemoteFolder.phoneFolder?.deletingLastPathComponent().lastPathComponent, expected, "\(folders)")
            XCTAssertEqual(RemoteFolder.shared("~/x"), "~/x", "a folder set stays the folder")
            XCTAssertEqual(RemoteFolder.shared(""), RemoteFolder.phoneFolder?.path ?? "", "\(folders)")
        }
    }

    func testPublishAndRelayRejectLinkedDestinations() throws {
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1800000000)
        let report = RemoteStatus(id: "sample", name: "Sample", written: now)
        let bytes = try report.encodedReport(delivery: .direct)
        for linkDirectory in [true, false] {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let source = root.appendingPathComponent("share")
            let phone = root.appendingPathComponent("phone")
            let other = root.appendingPathComponent("other")
            for dir in [source, other] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            let file = phone.appendingPathComponent("sample.json")
            let outside = other.appendingPathComponent("sample.json")
            try RemoteFolder.publishReport(bytes, to: source.appendingPathComponent("sample.json"))
            if linkDirectory {
                try fm.createSymbolicLink(at: phone, withDestinationURL: other)
            } else {
                try fm.createDirectory(at: phone, withIntermediateDirectories: true)
                try fm.createSymbolicLink(at: file, withDestinationURL: outside)
            }
            XCTAssertThrowsError(try RemoteFolder.publishReport(bytes, to: file))
            XCTAssertEqual(RemoteFolder.relay(from: source, to: phone, ownID: "own", now: now), [])
            XCTAssertFalse(fm.fileExists(atPath: outside.path))
        }
    }

    @MainActor func testCancelledRelayDoesNotPublishAfterCloudWait() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for cancelAt in ["source", "target", "neither"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let source = root.appendingPathComponent("source", isDirectory: true)
            let target = root.appendingPathComponent("target", isDirectory: true)
            for dir in [source, target] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let mac = RemoteStatus(id: "desk", name: "Example", written: dir == source ? now : now - 300)
                try mac.encodedReport(delivery: .direct).write(to: dir.appendingPathComponent("desk.json"))
            }
            let copied = await Task.detached {
                RemoteFolder.relay(from: source, to: target, ownID: "local", now: now) { url, _ in
                    if url.deletingLastPathComponent().lastPathComponent == cancelAt {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return .current
                }
            }.value
            let allowed = cancelAt == "neither"
            XCTAssertEqual(copied, allowed ? ["desk"] : [])
            let scan = RemoteFolder.scan(target, ownID: nil, download: false, now: now)
            XCTAssertEqual(scan.macs.first?.written, allowed ? now : now - 300)
            XCTAssertEqual(scan.macs.first?.phoneDelivery, allowed ? .relayed : .direct)
        }
    }

    func testPendingVersionsDoNotRefreshOrOverwriteReports() throws {
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let states: [(URLUbiquitousItemDownloadingStatus?, Bool)] = [
            (nil, false), (.current, false), (.downloaded, true), (.notDownloaded, true)
        ]
        for (state, pending) in states {
            for onSource in [false, true] {
                let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let source = root.appendingPathComponent("source", isDirectory: true)
                let target = root.appendingPathComponent("target", isDirectory: true)
                let checked = onSource ? source : target
                let status: RemoteFolder.DownloadStatus = { url, _ in
                    url.deletingLastPathComponent().path == checked.path ? state : .current
                }
                var cached = RemoteStatus(id: "desk", name: "Sample", written: now - 600)
                cached.observedAt = now - 400
                let file = "desk.json"
                for dir in [source, target] {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    var mac = cached
                    mac.written = dir == source ? now - 10 : now - 90
                    try mac.encodedReport(delivery: .direct).write(to: dir.appendingPathComponent(file))
                }
                let scan = RemoteFolder.scan(checked, ownID: nil, download: false, now: now, status: status)
                XCTAssertEqual(scan.downloading, pending ? [file] : [])
                XCTAssertEqual(scan.pendingFiles(after: [file, file]), pending ? [file] : [])
                XCTAssertEqual(scan.reconciled(with: [cached], at: now), ShareReader.merge([cached], scan, now: now))
                let kept = try XCTUnwrap(ShareReader.merge([cached], scan, now: now).first)
                XCTAssertEqual(kept.observedAt, pending ? cached.observedAt : now)
                XCTAssertEqual(kept.offline(at: now), pending)
                let receipt = try XCTUnwrap(PhoneSeen.receipt(scan: scan, pending: [file], at: now, build: nil, version: nil))
                XCTAssertEqual(receipt.counts?.pending, pending ? 1 : 0)
                XCTAssertEqual(receipt.counts?.direct, pending ? 0 : 1)
                let copied = RemoteFolder.relay(from: source, to: target, ownID: "local", now: now, status: status)
                XCTAssertEqual(copied, pending ? [] : ["desk"])
                let result = try XCTUnwrap(RemoteFolder.scan(target, ownID: nil, download: false, now: now).macs.first)
                XCTAssertEqual(result.written, now - (pending ? 90 : 10))
                XCTAssertEqual(result.phoneDelivery, pending ? .direct : .relayed)
                XCTAssertEqual(RemoteFolder.relay(from: source, to: target, ownID: "local", now: now),
                               pending ? ["desk"] : [])
            }
        }
    }

    func testRelaysOlderMacsIntoTheIPhonesFolder() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        func status(_ id: String, _ age: TimeInterval) -> RemoteStatus { RemoteStatus(id: id, name: id, written: t - age) }
        // (the shared folder's Macs, the iPhone folder's Macs, the iPhone folder's placeholders, what is copied)
        let cases: [([RemoteStatus], [RemoteStatus], [String], [String])] = [
            ([], [], [], []),
            ([status("mini", -600)], [status("mini", 30)], [], []),
            ([status("m1", 73), status("mini", 55)], [status("m1", 374), status("mini", 355)], [], ["m1", "mini"]),
            ([status("m1", 60), status("mini", 90)], [status("m1", 32400), status("mini", 32400)], [], ["m1", "mini"]),
            ([status("m1", 60), status("mini", 90)], [status("mini", 32400)], ["m1"], ["mini"]),
            ([status("mini", 60)], [], [], ["mini"]),                                   // missing there: copied
            ([status("mini", 60)], [status("mini", 120)], [], ["mini"]),                 // older there: replaced
            ([status("mini", 60)], [status("mini", 60)], [], []),                        // the same: left
            ([status("mini", 120)], [status("mini", 60)], [], []),                       // newer there (the Mac wrote it): left
            ([status("own", 0), status("mini", 60)], [], [], ["mini"]),                  // this Mac's own: never
            ([status("mini", 60), status("m1", 9000)], [], [], ["m1", "mini"]),          // offline ones too
            ([status("mini", 60)], [], ["mini"], []),                                    // still coming from iCloud: left
        ]
        for (shared, phone, placeholders, expected) in cases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appendingPathComponent("share"), target = root.appendingPathComponent("phone")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for m in shared { try RemoteStatus.coder().0.encode(m).write(to: source.appendingPathComponent(m.id + ".json")) }
            for m in phone { try RemoteStatus.coder().0.encode(m).write(to: target.appendingPathComponent(m.id + ".json")) }
            for id in placeholders { try Data().write(to: target.appendingPathComponent("." + id + ".json.icloud")) }
            let copied = RemoteFolder.relay(from: source, to: target, ownID: "own", now: t)
            XCTAssertEqual(copied.sorted(), expected, "\(shared.map(\.id)) over \(phone.map(\.id))")
            for id in expected {
                let read = RemoteFolder.scan(target, ownID: nil, download: false, now: t).macs.first { $0.id == id }
                XCTAssertEqual(read?.phoneDelivery, .relayed)
                XCTAssertEqual(read?.written, shared.first { $0.id == id }?.written, id)
            }
        }
    }
}

extension PhoneFolderTests {
    func testReceiptCoverageAndLegacyReads() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var scan = RemoteFolder.Scan()
        func report() -> PhoneSeen? {
            PhoneSeen.receipt(scan: scan, pending: ["sample-file"], at: now, build: "abcdef0", version: "1.0.2")
        }
        XCTAssertNil(report())
        scan.listed = true
        scan.downloading = ["sample-file", "other-file"]
        scan.problems = ["sample-file": "private error"]
        let rows: [(RemoteStatus.PhoneDelivery?, Double)] = [(.direct, 0), (.relayed, 5), (nil, 7), (.direct, 900)]
        for (index, record) in rows.enumerated() {
            var mac = RemoteStatus(id: "sample-id-\(index)", name: "sample-name", written: now - record.1)
            mac.phoneDelivery = record.0
            scan.macs.append(mac)
        }
        let receipt = try XCTUnwrap(report())
        XCTAssertEqual(receipt.macs, 4)
        XCTAssertEqual(receipt.counts, .init(direct: 1, relayed: 1, unknown: 1, stale: 1, pending: 2, problems: 1, matchingDirect: 0, unversionedDirect: 1))
        let (encoder, decoder) = PhoneSettings.coder()
        let data = try encoder.encode(receipt)
        let text = String(decoding: data, as: UTF8.self)
        for forbidden in ["sample-id", "sample-name", "sample-file", "private error"] {
            XCTAssertFalse(text.contains(forbidden))
        }
        XCTAssertEqual(try decoder.decode(PhoneSeen.self, from: data), receipt)
        let old = try decoder.decode(PhoneSeen.self, from: Data(#"{"read":"2026-01-02T10:00:00Z","macs":3}"#.utf8))
        XCTAssertNil(old.counts)
        XCTAssertNil(old.version)
        for (seconds, shouldWrite, current) in [(-180, true, false), (0, false, true), (299, false, true),
                                               (300, true, true), (900, true, false)] {
            XCTAssertEqual(receipt.shouldReplace(receipt, at: now + Double(seconds)), shouldWrite)
            XCTAssertEqual(receipt.current(at: now + Double(seconds)), current)
        }
        scan.macs = []
        XCTAssertFalse(try XCTUnwrap(report()).shouldReplace(receipt, at: now + 59))
        XCTAssertTrue(try XCTUnwrap(report()).shouldReplace(receipt, at: now + 60))
        XCTAssertTrue(receipt.shouldReplace(nil, at: now))
    }
}

extension PhoneFolderTests {
    func testUsageScanCannotBlockHeartbeat() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [(Double, Bool, Bool, PublicationSchedule.Usage)] = [
            (0, true, true, .waiting), (4.99, true, true, .waiting),
            (5, true, true, .omit), (600, true, true, .omit), (-1, true, true, .omit),
            (0, false, true, .ready), (1, true, false, .ready)
        ]
        for (age, scanning, enabled, expected) in cases {
            let result = PublicationSchedule.usage(at: start + age, started: scanning ? start : nil, enabled: enabled)
            XCTAssertEqual(result, expected)
        }
    }
}

extension PhoneFolderTests {
    func testOnlyPinnedRealDirectoriesCanReceiveReports() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("reports-\(UUID().uuidString)")
        let id = "com.example.deskdash"
        for component in ["root", "container", "documents", "none"] {
            let folder = base.appendingPathComponent(component)
            let root = folder.appendingPathComponent("Mobile Documents")
            let container = root.appendingPathComponent("iCloud~com~example~deskdash")
            let destination = container.appendingPathComponent("Documents")
            let other = folder.appendingPathComponent("other")
            try fm.createDirectory(at: other, withIntermediateDirectories: true)
            for (name, directory) in [("root", root), ("container", container), ("documents", destination)] {
                if name == component {
                    try fm.createSymbolicLink(at: directory, withDestinationURL: other)
                } else {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
                }
            }
            XCTAssertEqual(RemoteFolder.phoneFolder(in: root, bundleID: id) != nil, component == "none", component)
            for invalid in ["com..example.deskdash", "", ".deskdash", "com~example.deskdash", "../com.example.deskdash"] {
                XCTAssertNil(RemoteFolder.phoneFolder(in: root, bundleID: invalid))
            }
        }
    }
}

extension PhoneFolderTests {
    func testRelayRechecksConsentAndDestinationAfterScan() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fm = FileManager.default
        for change in ["redact", "move", "sourcePending", "targetPending", "placeholder", "fresh", "same", "removed", "unchanged"] {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            for folder in [source, target] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            let from = source.appendingPathComponent("desk.json")
            let to = target.appendingPathComponent("desk.json")
            var sample = RemoteStatus(id: "desk", name: "Example", written: now - 10)
            sample.sessions = [.init(kind: "sample", name: "Example task", project: "", state: "waiting", since: now - 50)]
            try sample.encodedReport(delivery: nil).write(to: from)
            sample.sessions = nil
            let redacted = try sample.encodedReport(delivery: nil)
            sample.written = now - 120
            let initial = try sample.encodedReport(delivery: .direct)
            try initial.write(to: to)
            sample.written = change == "fresh" ? now : now - 10
            let direct = try sample.encodedReport(delivery: .direct)
            var reads = [String: Int]()
            let copied = RemoteFolder.relay(from: source, to: target, ownID: "local", now: now) { url, _ in
                let folder = url.deletingLastPathComponent().lastPathComponent
                reads[folder, default: 0] += 1
                if folder == "target", reads[folder] == 1 {
                    do {
                        switch change {
                        case "redact": try redacted.write(to: from, options: .atomic)
                        case "move": try fm.moveItem(at: from, to: root.appendingPathComponent("prior"))
                        case "placeholder": try Data().write(to: target.appendingPathComponent(".desk.json.icloud"))
                        default: break
                        }
                    } catch { XCTFail(String(describing: error)) }
                }
                if reads[folder] == 2 {
                    if change == folder + "Pending" { return .downloaded }
                    if folder == "target", change == "removed" {
                        do { try fm.moveItem(at: to, to: root.appendingPathComponent("previous")) }
                        catch { XCTFail(String(describing: error)) }
                    }
                    if folder == "target", ["fresh", "same"].contains(change) {
                        do { try direct.write(to: to, options: .atomic) } catch { XCTFail(String(describing: error)) }
                    }
                }
                return .current
            }
            XCTAssertEqual(copied, change == "unchanged" ? ["desk"] : [], change)
            if change == "removed" {
                XCTAssertFalse(fm.fileExists(atPath: to.path))
            } else if change != "unchanged" {
                XCTAssertEqual(try Data(contentsOf: to), ["fresh", "same"].contains(change) ? direct : initial, change)
            }
        }
    }
}

extension PhoneFolderTests {
    func testReaderRevisionCountsOnlyCurrentDirectReports() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var scan = RemoteFolder.Scan()
        scan.listed = true
        let rows: [(RemoteStatus.PhoneDelivery?, String?, Double)] = [
            (.direct, "abc1234", 5), (.direct, "abc1235", 5), (.direct, nil, 5),
            (.direct, "invalid", 5), (.relayed, "abc1234", 5), (nil, "abc1234", 5), (.direct, "abc1234", 3600)
        ]
        for (i, row) in rows.enumerated() {
            var mac = RemoteStatus(id: "sample-\(i)", name: "Example", written: now - row.2)
            mac.phoneDelivery = row.0
            mac.build = row.1.map { .init(commit: $0, date: now) }
            scan.macs.append(mac)
        }
        func receipt(_ build: String?) throws -> PhoneSeen {
            try XCTUnwrap(PhoneSeen.receipt(scan: scan, pending: [], at: now, build: build, version: nil))
        }
        for reader in [nil, "", "invalid", "12345"] {
            XCTAssertNil(try receipt(reader).counts?.matchingDirect)
        }
        let first = try receipt("abc1234")
        XCTAssertEqual(first.counts?.matchingDirect, 1)
        XCTAssertEqual(first.counts?.unversionedDirect, 2)
        let data = try PhoneSettings.coder().0.encode(first)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("abc1235"))
        scan.macs[1].build?.commit = "abc1234"
        let next = try receipt("abc1234")
        XCTAssertEqual(next.counts?.matchingDirect, 2)
        XCTAssertTrue(next.shouldReplace(first, at: now + 60))
    }

    /// A background job may start unable to bring down evicted iCloud items (EDEADLK on any lstat or write inside an
    /// evicted folder); the share side turns that on for the whole process.
    func testAllowsEvictedICloudFiles() {
        let was = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, max(was, 0)) }
        for start in [IOPOL_MATERIALIZE_DATALESS_FILES_OFF, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT,
                      IOPOL_MATERIALIZE_DATALESS_FILES_ON] {
            setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, start)
            RemoteFolder.allowEvictedFiles()
            XCTAssertTrue(RemoteFolder.allowsEvictedFiles, "from \(start)")
            RemoteFolder.allowEvictedFiles()
            XCTAssertTrue(RemoteFolder.allowsEvictedFiles, "again from \(start)")
        }
    }
}
