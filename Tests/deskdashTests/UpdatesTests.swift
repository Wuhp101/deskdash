import XCTest
@testable import UpdateCore
@testable import deskdash

final class UpdatesTests: XCTestCase {
    func testClockTicksEvenWhenRotationIsPaused() {
        for (start, turns, expected): (Double, [Double], [Double]) in [
            (0, [], [0, 60, 120, 180, 240, 300]),
            (59, [], [59, 60, 120, 180, 240, 300]),
            (15, [0, 15, 60, 120, 180], [15, 60, 120, 180, 240, 300]),
            (15, [45, 75, 105, 315], [15, 45, 60, 75, 105, 120, 180, 240, 300, 315]),
        ] {
            let dates = WidgetSchedule.dates(from: Date(timeIntervalSince1970: start),
                                             turns: turns.map { Date(timeIntervalSince1970: $0) })
            XCTAssertEqual(dates.map(\.timeIntervalSince1970), expected)
        }
    }

    func testEnrollment() {
        for (build, local, registered, loaded, expected): (Int, Int?, Bool, Bool, Bool) in [
            (1, nil, false, false, true), (2, 1, true, true, true), (2, 1, false, false, false),
            (2, 2, true, true, false), (1, 2, true, false, false), (0, nil, false, false, false),
            (1, nil, true, false, true), (2, 2, true, false, true), (2, 2, false, false, false)
        ] {
            XCTAssertEqual(Enrollment.needed(embedded: build, local: local, registered: registered, loaded: loaded), expected)
        }
        let home = "/Users/example"
        for (folder, valid) in [("/Applications", true), (home + "/Applications", true),
                                ("/Volumes/Test", false), (home + "/Downloads", false)] {
            let path = folder + "/deskdash Widgets.app"
            let report = "program = " + path + Component.widgets.executable + "\npid = 4"
            XCTAssertEqual(Enrollment.standalone(home: home, report: report)?.path, valid ? path : nil)
        }
    }

    func testBootstrap() {
        let dock = "/Example/deskdash.app"
        let widgets = "/Applications/deskdash Widgets.app"
        let feeder = widgets + "/Contents/Helpers/deskdash Feeder.app"
        for (path, service, release, expected): (String, String, Int, String?) in [
            (dock, "local.deskdash", 1, dock), (dock, "local.deskdash", 0, nil),
            (feeder, "local.deskdash.widgets", 1, widgets), (feeder, "local.deskdash.widgets.agent", 1, widgets),
            (dock, "local.deskdash.widgets", 1, nil), (feeder, "local.deskdash", 1, nil),
            (dock, "application.local.deskdash", 1, nil), (widgets, "", 1, nil)
        ] {
            let result = UpdateBootstrap.helper(in: URL(fileURLWithPath: path), service: service, release: release)
            XCTAssertEqual(result?.path, expected.map { $0 + "/Contents/Helpers/deskdash Updates.app/Contents/MacOS/updates" })
        }
    }

    func testRelease() throws {
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        for (build, hash, allowed) in [(20261213010000, digest, true), (0, digest, false), (-1, digest, false),
            (100000000000000, digest, false), (1, "../", false), (1, String(repeating: "g", count: 64), false)] {
            let input = Data("{\"build\":\(build),\"sha256\":\"\(hash)\"}".utf8)
            let release = try? Release.parse(input)
            XCTAssertEqual(release != nil, allowed)
            if let release {
                XCTAssertEqual(release.filename, "deskdash-20261213010000.dmg")
                try release.verify(Data("abc".utf8))
                XCTAssertThrowsError(try release.verify(Data("xyz".utf8)))
            }
        }
    }

    func testDestinations() {
        let home = "/Users/example"
        let widget = home + "/Applications/deskdash Widgets.app"
        let dock = "/Volumes/Example Disk/Apps/deskdash.app"
        for (kind, path, args, expected): (Component, String, [String], String?) in [
            (.widgets, widget, ["widgets"], widget), (.widgets, widget, [], nil),
            (.widgets, dock, ["widgets"], nil), (.dock, dock, [], dock), (.dock, widget, [], nil),
            (.dock, "../deskdash.app", [], nil)] {
            XCTAssertEqual(kind.destination(home: home, arguments: [path + kind.executable] + args)?.path, expected)
        }
        for (id, allowed) in [("0123456789abcdef", true), ("../", false), ("", false), ("0123456789abcdef\n", false)] {
            XCTAssertEqual(UpdateReceipt.file(home: home, id: id) != nil, allowed)
        }
    }

    func testOnlyRetireTheInstalledWidgetExtension() {
        let live = URL(fileURLWithPath: "/Applications/deskdash Widgets.app")
        let previous = URL(fileURLWithPath: "/Example/old/deskdash Widgets.app")
        let suffix = "/Contents/PlugIns/DeskDashWidgets.appex/Contents/MacOS/DeskDashWidgets"
        for (path, expected) in [(live.path + suffix, true), (previous.path + suffix, true),
                                 (live.path + suffix + ".old", false), ("/Other.app" + suffix, false),
                                 (live.path + Component.widgets.executable, false)] {
            XCTAssertEqual(Component.widgets.ownsExtension(path, live: live, previous: previous), expected)
            XCTAssertFalse(Component.dock.ownsExtension(path, live: live, previous: previous))
        }
    }

    func testRunningService() {
        let live = URL(fileURLWithPath: "/Example Disk/deskdash.app")
        let program = "program = " + live.path + Component.dock.executable
        for (text, expected): (String, Int?) in [
            ("\t" + program + "\n\tpid = 42\n", 42), (program, nil),
            (program + ".old\npid = 12", nil), (program + "\npid = 0", nil),
            ("program = /other\npid = 42", nil), (program + "\nparent pid = 5", nil)
        ] {
            XCTAssertEqual(Component.dock.pid(in: text, live: live), expected)
        }
    }

    func testPolicy() {
        for (build, installed, expected): (Int, Int, InstallState.Plan) in [
            (2, 1, .blocked), (3, 1, .blocked), (4, 4, .current), (4, 5, .blocked), (5, 4, .install)] {
            XCTAssertEqual(InstallState(highest: 3, rejected: 3).plan(build: build, installed: installed), expected)
        }
        XCTAssertEqual(InstallState(pending: "old").plan(build: 2, installed: 1), .recover)
    }

    func testExchangeAndRecovery() throws {
        let fm = FileManager.default
        for mode in ["success", "restart fails", "before swap", "after swap", "wrong version", "rollback fails"] {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let live = dir.appendingPathComponent("live.app"), staged = dir.appendingPathComponent("stage.app")
            for (folder, value) in [(live, "1"), (staged, "2")] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(value.utf8).write(to: folder.appendingPathComponent("version"))
            }
            var starts = 0
            let tx = Transaction(live: live, journal: dir.appendingPathComponent("journal"), restart: { previous in
                XCTAssertEqual(previous.path, staged.path)
                starts += 1
                if (mode == "restart fails" && starts == 1) || (mode == "rollback fails" && starts <= 2) {
                    throw Problem.unavailable
                }
            }, version: { try Int(String(contentsOf: $0.appendingPathComponent("version"), encoding: .utf8)) ?? 0 })
            switch mode {
            case "success": try tx.install(staged, build: 2)
            case "before swap", "after swap":
                try tx.save(InstallState(highest: 2, pending: staged.path))
                if mode == "after swap" { try exchange(live, staged) }
                try tx.recover()
            case "wrong version": XCTAssertThrowsError(try tx.install(staged, build: 3))
            default:
                XCTAssertThrowsError(try tx.install(staged, build: 2))
                if mode == "rollback fails" {
                    XCTAssertNotNil(try tx.read().pending)
                    try tx.recover()
                }
            }
            XCTAssertEqual(try tx.version(live), mode == "success" ? 2 : 1, mode)
            XCTAssertEqual(try tx.version(staged), mode == "success" ? 1 : 2, mode)
            XCTAssertNil(try tx.read().pending)
            if mode != "success" && mode != "wrong version" { XCTAssertEqual(try tx.read().rejected, 2) }
        }
    }
}

extension UpdatesTests {
    func testInterruptedEnrollmentAndExplicitPause() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        XCTAssertNil(try Enrollment.Intent.read(in: support))
        let cases: [(Enrollment.Intent, Int?, Bool, Bool, Bool)] = [
            (.installing, 2, false, false, true), (.installing, 2, true, true, true),
            (.installing, 3, false, false, false), (.enabled, 2, true, true, false),
            (.enabled, 2, true, false, true), (.enabled, 2, false, false, false),
            (.paused, 1, true, false, false), (.paused, nil, false, false, false),
            (.paused, 2, false, false, false)
        ]
        for (intent, local, registered, loaded, expected) in cases {
            try intent.write(in: support)
            let actual = try Enrollment.Intent.read(in: support)
            XCTAssertEqual(actual, intent)
            XCTAssertEqual(Enrollment.needed(embedded: 2, local: local, registered: registered, loaded: loaded,
                                              intent: actual), expected)
        }
        try Data("unknown".utf8).write(to: support.appendingPathComponent("enrollment.json"))
        XCTAssertThrowsError(try Enrollment.Intent.read(in: support))
    }
}

extension UpdatesTests {
    func testDeferredReloadIncludesActualExpiryAndOldClockTicks() {
        let now = Date(timeIntervalSince1970: 1_800_000_031)
        let turn = now + 14
        var feed = WidgetFeed()
        feed.written = now - 20
        let remote = RemoteStatus(id: "demo", name: "Test", written: now - 5.2, every: 300)
        feed.remotes = [remote]
        for legacy in [true, false] {
            let dates = WidgetSchedule.dates(from: now, turns: [turn], feed: feed, legacyClock: legacy)
            XCTAssertEqual(dates.first, now)
            XCTAssertEqual(dates, Array(Set(dates)).sorted())
            XCTAssertTrue(dates.contains(turn))
            XCTAssertTrue(dates.contains(now + 415))
            XCTAssertTrue(dates.contains(now + 1015))
            XCTAssertTrue(dates.contains(now + 881))
            XCTAssertTrue(dates.contains(now + 3209) == legacy)
            XCTAssertLessThan(dates.count, 80)
        }
        for (age, expected) in [(-121, true), (-120, false), (0, false), (900, false), (901, true)] {
            XCTAssertEqual(WidgetSchedule.stale(written: now - Double(age), at: now), expected)
        }
        feed.remotes = (0..<500).map { i in
            RemoteStatus(id: String(i), name: "Example", written: now - Double(i))
        }
        let fleet = WidgetSchedule.dates(from: now, turns: [turn], feed: feed)
        XCTAssertTrue(fleet.contains(turn))
        XCTAssertLessThan(fleet.count, 80)
    }
}

extension UpdatesTests {
    func testBackgroundEnrollmentRetriesOnlyTransientLaunchFailures() throws {
        let cases: [([Problem], [TimeInterval], Problem?)] = [
            ([], [], nil), ([.unavailable], [2], nil), ([.noService, .busy], [2, 8], nil),
            ([.busy, .noService, .unavailable], [2, 8, 30], nil),
            ([.noService, .noService, .noService, .noService], [2, 8, 30], .noService),
            ([.invalid], [], .invalid), ([.restart], [], .restart),
            ([.busy, .invalid], [2], .invalid)
        ]
        for (failures, expected, error) in cases {
            var delays: [TimeInterval] = []
            var calls = 0
            var caught: Problem?
            do {
                try Enrollment.retryStartup(wait: { delays.append($0) }) {
                    defer { calls += 1 }
                    if calls < failures.count { throw failures[calls] }
                }
            } catch let failure as Problem { caught = failure }
            XCTAssertEqual(caught, error)
            XCTAssertEqual(delays, expected)
            XCTAssertEqual(calls, expected.count + 1)
        }
        var paused = false
        try Enrollment.retryStartup(wait: { _ in paused = true }) {
            guard Enrollment.needed(embedded: 2, local: nil, registered: false, loaded: false,
                                    intent: paused ? .paused : .installing) else { return }
            if paused { XCTFail("Pause must survive a retry") }
            throw Problem.noService
        }
        XCTAssertTrue(paused)
    }
}

extension UpdatesTests {
    func testInstallationEvidence() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (outcome, build, offset, valid) in [
            (UpdateReceipt.Outcome.installed, 0, 0.0, false), (.installed, 23, 120, true),
            (.installed, 23, 121, false), (.restored, 0, 0, false), (.restored, 2, 0, true),
            (.failed, 0, 0, true), (.waiting, 0, 0, true), (.paused, 0, 0, true),
            (.paused, 3, 0, false), (.installed, 100_000_000_000_000, 0, false)
        ] {
            let receipt = UpdateReceipt(outcome: outcome, build: Int64(build), checked: now + offset)
            XCTAssertEqual(receipt.valid(at: now), valid)
        }
        let installed = UpdateReceipt(outcome: .installed, build: 23, checked: now - 3600)
        let rows: [(Int64?, Double, Bool)] = [(nil, 0, false), (23, 0, true), (22, 0, false),
                                             (20300101120000, 0, false), (24, 0, false),
                                             (23, -301, false), (23, 121, false)]
        for (release, offset, expected) in rows {
            let status = RemoteStatus(id: "example", name: "Sample", written: now + offset,
                                      build: .init(commit: "example", date: now - 7200, release: release))
            let (encoder, decoder) = RemoteStatus.coder()
            let decoded = try decoder.decode(RemoteStatus.self, from: encoder.encode(status))
            XCTAssertEqual(decoded.build?.release, release)
            XCTAssertEqual(decoded.confirms(installed, at: now), expected)
            XCTAssertFalse(decoded.confirms(.init(outcome: .failed, build: 23, checked: now), at: now))
        }
    }

    func testPrivateReceiptBoundary() throws {
        let fm = FileManager.default
        let id = "0123456789abcdef"
        let receipt = UpdateReceipt(outcome: .installed, build: 42, checked: Date(timeIntervalSince1970: 1_700_000_000))
        for kind in ["normal", "channel", "receipts", "file", "oversized", "future"] {
            let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let channel = UpdateReceipt.channel(home: root.path)
            let file = try XCTUnwrap(UpdateReceipt.file(home: root.path, id: id))
            let records = file.deletingLastPathComponent()
            let target = root.appendingPathComponent("other")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createDirectory(at: channel.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(receipt)
            if kind == "channel" { try fm.createSymbolicLink(at: channel, withDestinationURL: target) }
            else { try fm.createDirectory(at: channel, withIntermediateDirectories: true) }
            if kind == "receipts" { try fm.createSymbolicLink(at: records, withDestinationURL: target) }
            else if kind != "normal" { try fm.createDirectory(at: records, withIntermediateDirectories: true) }
            switch kind {
            case "normal":
                XCTAssertTrue(receipt.publish(home: root.path, id: id))
                XCTAssertEqual(UpdateReceipt.read(home: root.path, id: id), receipt)
                let paused = UpdateReceipt(outcome: .paused, build: 0, checked: receipt.checked + 1)
                XCTAssertTrue(paused.publish(home: root.path, id: id))
                XCTAssertEqual(UpdateReceipt.read(home: root.path, id: id), paused)
                continue
            case "file":
                let original = target.appendingPathComponent("example.json")
                try data.write(to: original)
                try fm.createSymbolicLink(at: file, withDestinationURL: original)
            case "oversized": try (data + Data(repeating: 32, count: 4096)).write(to: file)
            case "future":
                try JSONEncoder().encode(UpdateReceipt(outcome: .installed, build: 42, checked: Date() + 7200)).write(to: file)
            default: try data.write(to: file)
            }
            XCTAssertNil(UpdateReceipt.read(home: root.path, id: id), kind)
            if ["channel", "receipts", "file"].contains(kind) {
                let paused = UpdateReceipt(outcome: .paused, build: 0, checked: receipt.checked)
                XCTAssertFalse(paused.publish(home: root.path, id: id), kind)
                XCTAssertEqual(try Data(contentsOf: file), data)
            }
        }
    }
}
