import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for other Macs (Sources/deskdash/RemoteStatus.swift; docs/other-macs.md): decoding a status file
// of every vintage, the offline rule, the names a synced folder holds, one pass over a folder, and meters across Macs.
// Every Mac, number and name here is made up.

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let ms = 1_800_000_000_000  // `now` as the files write it

private func mac(_ id: String, _ name: String = "Mac", age: TimeInterval = 0, every: Double? = nil, meters: [Meter]? = nil)
    -> RemoteStatus {
    RemoteStatus(id: id, name: name, written: now - age, every: every, meters: meters)
}

private func window(_ id: String, _ used: Double, updated: TimeInterval?, plan: String? = nil, label: String? = nil,
                    kind: Meter.Kind = .window) -> Meter {
    Meter(id: id, name: "Claude", label: label, kind: kind, value: used, limit: nil, unit: "%", resetsAt: now + 3600,
          windowSeconds: 604800, updatedAt: updated.map { now + $0 }, group: "claude", plan: plan, warnBelow: nil,
          critBelow: nil)
}

final class RemoteStatusDecodingTests: XCTestCase {
    struct Case {
        let name: String
        let json: String
        /// nil: the file is not a status at all.
        let decodes: Bool
        var check: ((RemoteStatus) -> Void)? = nil
    }

    func testDecoding() {
        let system = #""system":{"cpu":0.31,"cores":10,"load":2.1,"temperature":48,"thermal":0,"memoryUsed":9e9,"memoryTotal":16e9,"pressure":1,"swapUsed":0,"volumes":[{"name":"Macintosh HD","isInternal":true,"total":5e11,"free":2e11}],"cpuHistory":[0.1,null,0.3],"memoryHistory":[],"temperatureHistory":[],"top":[]}"#
        let cases: [Case] = [
            Case(name: "everything, version 1",
                 json: #"{"version":1,"id":"a1","name":"Studio Mac","written":\#(ms),"every":60,\#(system),"battery":{"level":0.5,"charging":true,"onPower":true,"lowPower":false},"agents":{"waiting":1,"working":2,"done":0,"idle":3},"sessions":[{"kind":"claude","name":"Fix it","project":"web","state":"waiting","since":\#(ms)}],"tokens":{"today":1200,"week":9000,"byAgent":{"claude":1200},"weekByAgent":{"claude":8000,"codex":1000}},"meters":[{"id":"claude-week","name":"Claude","kind":"window","value":40,"updatedAt":\#(ms)}]}"#,
                 decodes: true) { m in
                XCTAssertEqual(m.id, "a1")
                XCTAssertEqual(m.name, "Studio Mac")
                XCTAssertEqual(m.written, now)
                XCTAssertEqual(m.every, 60)
                XCTAssertEqual(m.system?.cpu, 0.31)
                XCTAssertEqual(m.system?.cpuHistory, [0.1, nil, 0.3])
                XCTAssertEqual(m.battery?.charging, true)
                XCTAssertEqual(m.agents, RemoteStatus.Agents(waiting: 1, working: 2, done: 0, idle: 3))
                XCTAssertEqual(m.sessions?.first?.name, "Fix it")
                XCTAssertEqual(m.tokens?.weekByAgent["codex"], 1000)
                XCTAssertEqual(m.meters?.all.first?.updatedAt, now)
            },
            Case(name: "only what is required", json: #"{"name":"Mac mini","written":\#(ms)}"#, decodes: true) { m in
                XCTAssertEqual(m.version, 1)
                XCTAssertEqual(m.id, "")  // the folder's reader takes it from the file's name
                XCTAssertNil(m.system)
                XCTAssertNil(m.agents)
                XCTAssertNil(m.tokens)
                XCTAssertNil(m.meters)
                XCTAssertNil(m.every)
            },
            Case(name: "a newer deskdash's file: unknown parts ignored",
                 json: #"{"version":3,"id":"b2","name":"Office iMac","written":\#(ms),"gpuCores":40,"agents":{"waiting":2,"blocked":5},"tokens":{"today":5,"week":8,"cost":1.2}}"#,
                 decodes: true) { m in
                XCTAssertEqual(m.version, 3)
                XCTAssertEqual(m.agents?.waiting, 2)
                XCTAssertEqual(m.agents?.working, 0)
                XCTAssertEqual(m.tokens?.today, 5)
                XCTAssertEqual(m.tokens?.week, 8)
            },
            Case(name: "a part of another shape is left out, not the file",
                 json: #"{"name":"Mac","written":\#(ms),"system":{"cpu":"high"},"battery":[1],"agents":{"waiting":2}}"#,
                 decodes: true) { m in
                XCTAssertNil(m.system)
                XCTAssertNil(m.battery)
                XCTAssertEqual(m.agents?.waiting, 2)
            },
            Case(name: "a meter this build cannot read is skipped",
                 json: #"{"name":"Mac","written":\#(ms),"meters":[{"id":"x","kind":"gauge"},{"id":"or","name":"OpenRouter","kind":"balance","value":3}]}"#,
                 decodes: true) { m in
                XCTAssertEqual(m.meters?.all.map(\.id), ["or"])
            },
            Case(name: "no name", json: #"{"id":"c","written":\#(ms)}"#, decodes: false),
            Case(name: "no time", json: #"{"id":"c","name":"Mac"}"#, decodes: false),
            Case(name: "time as text", json: #"{"name":"Mac","written":"yesterday"}"#, decodes: false),
            Case(name: "an array", json: #"[{"name":"Mac","written":\#(ms)}]"#, decodes: false),
            Case(name: "not JSON", json: "Mac", decodes: false),
        ]
        let decoder = RemoteStatus.coder().1
        for c in cases {
            let decoded = try? decoder.decode(RemoteStatus.self, from: Data(c.json.utf8))
            XCTAssertEqual(decoded != nil, c.decodes, c.name)
            if let decoded { c.check?(decoded) }
        }
    }

    func testRoundTrip() throws {
        var status = mac("a1", "Studio Mac", every: 300, meters: [window("claude-week", 40, updated: -60)])
        status.agents = .init(waiting: 1, working: 2)
        status.tokens = .init(today: 10, week: 70, byAgent: ["claude": 10], weekByAgent: ["claude": 70])
        let (encoder, decoder) = RemoteStatus.coder()
        XCTAssertEqual(try decoder.decode(RemoteStatus.self, from: encoder.encode(status)), status)
        // Two writes of the same numbers are the same status, whenever they were written.
        var later = status
        later.written += 60
        XCTAssertTrue(later.sameAs(status))
        later.agents?.waiting = 0
        XCTAssertFalse(later.sameAs(status))
    }

    func testFeedWithRemotes() throws {
        // A feed from before other Macs decodes with none; one with them reads back alike, and older widget builds
        // simply do not know the key.
        let old = #"{"version":1,"written":\#(ms),"chinese":false,"use24h":true,"pages":[],"sessions":[],"markets":[],"limits":[]}"#
        let (encoder, decoder) = WidgetFeed.coder()
        XCTAssertNil(try decoder.decode(WidgetFeed.self, from: Data(old.utf8)).remotes)
        var feed = WidgetFeed()
        feed.written = now
        feed.remotes = [mac("a1", "Studio Mac"), mac("b2", "Office iMac", age: 600)]
        XCTAssertEqual(try decoder.decode(WidgetFeed.self, from: encoder.encode(feed)), feed)
    }

    @MainActor func testDisplayPrivacyDuringConfigRecovery() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("config.json")
        let store = ConfigStore(path: file.path)
        XCTAssertTrue(store.loadForDisplay().config.share.publish)
        let disabled = Data(#"{"share":{"publish":false},"language":"ja"}"#.utf8)
        try disabled.write(to: file)
        let previous = store.loadForDisplay().config
        XCTAssertFalse(previous.share.publish)
        for bad in ["{", "null", "{share:null}", "{share:{publish:null}}",
                    "{share:{usage:null}}", "{share:{publish:1}}", "{language:5}"] {
            let bytes = Data(bad.utf8)
            try bytes.write(to: file, options: .atomic)
            let startup = ConfigStore(path: file.path).loadForDisplay()
            XCTAssertNotNil(startup.error, bad)
            XCTAssertFalse(startup.config.share.publish, bad)
            let live = store.loadForDisplay(previous: previous)
            XCTAssertFalse(live.config.share.publish, bad)
            XCTAssertEqual(live.config.language, "ja")
            XCTAssertFalse(live.config.dyson.enabled)
            XCTAssertTrue(live.config.tokens.history.isEmpty)
            XCTAssertTrue(live.config.agents.localTools.isEmpty)
            store.save(Config())
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        try fm.moveItem(at: file, to: dir.appendingPathComponent("moved.json"))
        XCTAssertFalse(store.loadForDisplay(previous: previous).config.share.publish)
        for enabled in [false, true] {
            try Data("{share:{publish:\(enabled),},}".utf8).write(to: file, options: .atomic)
            let restored = store.loadForDisplay(previous: previous)
            XCTAssertNil(restored.error)
            XCTAssertEqual(restored.config.share.publish, enabled)
        }
    }

    func testConfig() throws {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let none = try decoder.decode(Config.self, from: Data("{}".utf8)).share
        XCTAssertEqual(none, Config.Share())
        XCTAssertEqual(none.folder, "")  // off until a folder is set
        XCTAssertTrue(none.publish)
        XCTAssertFalse(none.sessionNames)
        let some = try decoder.decode(Config.self, from: Data(#"{"share":{"folder":"~/Sync/deskdash"}}"#.utf8)).share
        XCTAssertEqual(some.folder, "~/Sync/deskdash")
        XCTAssertTrue(some.publish)
        XCTAssertEqual(some.name, "")
    }
}

final class RemoteFolderTests: XCTestCase {
    func testLoadAndPressure() {
        let cases: [(Double?, ReportSignal)] = [(nil, .unknown), (0, .normal), (0.59, .normal), (0.60, .elevated),
                                                (0.849, .elevated), (0.85, .high), (1, .high), (-1, .unknown)]
        for (load, expected) in cases { XCTAssertEqual(ReportSignal.load(load), expected) }
        XCTAssertEqual([0, 1, 2, 4].map(ReportSignal.memory), [.unknown, .normal, .elevated, .high])
    }

    func testLateReports() {
        for (age, interval, delayed) in [(300,60,false), (301,60,true), (374,60,true), (900,60,true),
                                          (901,60,false), (420,300,false), (421,300,true), (32400,60,false)] {
            XCTAssertEqual(mac("x", age: Double(age), every: Double(interval)).reportDelayed(at: now), delayed)
        }
    }

    func testOffline() {
        // (how long ago it was written, the interval its writer gave, offline?)
        let cases: [(TimeInterval, Double?, Bool)] = [
            (0, nil, false),
            (299, nil, false),
            (300, nil, false),  // older than five minutes is offline; five exactly is not yet
            (301, nil, true),
            (360, 60, true),  // six minutes
            (301, 60, true),
            (400, 300, false),  // a Mac on battery writes every 5 minutes: 2 more minutes of grace
            (420, 300, false),
            (421, 300, true),
            (-121, nil, true), (-120, nil, false),  // its clock runs ahead of this one
            (40 * 86400, nil, true),
        ]
        for (age, every, offline) in cases {
            XCTAssertEqual(mac("x", age: age, every: every).offline(at: now), offline, "\(age) s old, every \(every ?? 0)")
        }
    }

    func testNames() {
        let cases: [(String, RemoteFolder.Entry?)] = [
            ("5f0c1e9a7b3d2468.json", .status("5f0c1e9a7b3d2468")),
            (".5f0c1e9a7b3d2468.json.icloud", .placeholder("5f0c1e9a7b3d2468")),
            ("a2bc 2.json", .status("a2bc 2")),  // a sync's conflict copy: the id inside decides
            ("studio.json", .status("studio")),
            (".DS_Store", nil),
            (".json", nil),
            (".json.icloud", nil),
            ("..x.json.icloud", nil),
            (".x.json", nil),  // hidden: a writer's own temporary file
            ("x.json.tmp", nil),
            ("x.json.sb-12ab-XyZ", nil),  // what an atomic write leaves for a moment
            ("x.txt", nil),
            ("x", nil),
            (".x.txt.icloud", nil),
        ]
        for (name, entry) in cases { XCTAssertEqual(RemoteFolder.entry(name), entry, name) }
    }

    func testScan() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deskdash-remotes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let encoder = RemoteStatus.coder().0
        func put(_ name: String, _ status: RemoteStatus) throws {
            try encoder.encode(status).write(to: dir.appendingPathComponent(name))
        }
        try put("mine.json", mac("mine", "This Mac"))
        var source = mac("studio", "Studio Mac", age: 30)
        source.observedAt = now - 6000
        try put("studio.json", source)
        try put("studio 2.json", mac("studio", "Studio Mac", age: 400))  // an older conflict copy: the newer wins
        try put("ahead.json", mac("studio", age: -86400))
        try put("unsafe.json", mac("../example"))
        try put("old.json", mac("", "Old Mac", age: 6 * 60))  // no id inside: the file's name
        try put("mine 2.json", mac("mine", "This Mac", age: 10))  // this Mac's own, under another name
        try Data("{".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data(#"{"id":"half","name":"Half"#.utf8).write(to: dir.appendingPathComponent("half.json"))  // the sync's half
        try Data(#"{"id":1}"#.utf8).write(to: dir.appendingPathComponent("other.json"))  // whole, not a status
        try Data().write(to: dir.appendingPathComponent("empty.json"))
        try Data(repeating: 32, count: RemoteFolder.maxBytes + 1).write(to: dir.appendingPathComponent("huge.json"))
        try Data("x".utf8).write(to: dir.appendingPathComponent(".laptop.json.icloud"))
        try Data("x".utf8).write(to: dir.appendingPathComponent(".mine.json.icloud"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder.json"), withIntermediateDirectories: true)

        let scan = RemoteFolder.scan(dir, ownID: "mine", download: false, now: now)
        XCTAssertTrue(scan.listed)
        XCTAssertEqual(Set(scan.macs.map(\.id)), ["studio", "old"])
        XCTAssertEqual(scan.macs.first { $0.id == "studio" }?.written, now - 30)
        XCTAssertEqual(scan.macs.first { $0.id == "studio" }?.observedAt, now)
        XCTAssertEqual(scan.downloading, ["laptop.json"])
        XCTAssertEqual(Set(scan.problems.keys), ["ahead.json", "unsafe.json", "broken.json", "half.json", "other.json", "empty.json", "huge.json"])
        XCTAssertEqual(scan.problems["half.json"]?.hasPrefix("cut short"), true)
        XCTAssertEqual(scan.problems["broken.json"]?.hasPrefix("cut short"), true)
        XCTAssertEqual(scan.problems["other.json"]?.hasPrefix("not a status file"), true)

        let shown = RemoteFolder.shown(scan.macs, at: now)
        XCTAssertEqual(shown.map(\.name), ["Studio Mac", "Old Mac"])  // online first
        XCTAssertEqual(shown.map { $0.offline(at: now) }, [false, true])

        XCTAssertFalse(RemoteFolder.scan(dir.appendingPathComponent("missing"), ownID: nil).listed)
    }

    /// What the widgets show after a pass over the folder: a pass that could not read a Mac keeps what it last said.
    func testMergeAfterAPass() {
        let studio = mac("studio", "Studio Mac", age: 30), laptop = mac("laptop", "Laptop", age: 200)
        let newer = mac("studio", "Studio Mac", age: 5)
        func scan(_ macs: [RemoteStatus], problems: [String] = [], downloading: [String] = [], listed: Bool = true)
            -> RemoteFolder.Scan {
            var s = RemoteFolder.Scan()
            s.macs = macs
            s.problems = Dictionary(uniqueKeysWithValues: problems.map { ($0, "could not be read") })
            s.downloading = downloading
            s.listed = listed
            return s
        }
        let cases: [(String, [RemoteStatus], RemoteFolder.Scan, TimeInterval, [RemoteStatus])] = [
            ("late copy after reconnect", [newer], scan([studio]), 0, [newer]),
            ("recover after clock correction", [mac("studio", age: -3600)], scan([studio]), 0, [studio]),
            ("both read: what the pass says", [studio, laptop], scan([newer, laptop]), 0, [laptop, newer]),
            ("a file gone from the folder: its Mac goes", [studio, laptop], scan([newer]), 0, [newer]),
            ("one could not be read: it keeps what it last said", [studio, laptop],
             scan([newer], problems: ["laptop.json"]), 0, [laptop, newer]),
            ("one is still coming down from iCloud: kept too", [studio, laptop],
             scan([newer], downloading: ["laptop.json"]), 0, [laptop, newer]),
            ("both coming down, as after a wake: both kept", [studio, laptop],
             scan([], downloading: ["laptop.json", "studio.json"]), 0, [laptop, studio]),
            ("coming down and never read before: nothing to keep", [], scan([], downloading: ["laptop.json"]), 0, []),
            ("read and also named as a problem (a conflict copy): once", [studio],
             scan([newer], problems: ["studio 2.json"]), 0, [newer]),
            ("the folder could not be listed just now: everything kept", [studio, laptop],
             scan([], listed: false), 60, [studio, laptop]),
            ("not listed for ten minutes: nothing", [studio, laptop], scan([], listed: false), 600, []),
        ]
        for (name, previous, pass, unlistedFor, expected) in cases {
            XCTAssertEqual(ShareReader.merge(previous, pass, unlistedFor: unlistedFor, now: now), expected, name)
        }
    }

    func testObservationIsLocalAndPreservesSourceTime() throws {
        var first = mac("desk", age: 600)
        first.observedAt = now - 40
        first.phoneDelivery = .relayed
        for (age, route, expectedAge, expectedRead, expectedRoute): (Double, RemoteStatus.PhoneDelivery?, Double, Double, RemoteStatus.PhoneDelivery?) in [
            (600, .relayed, 600, 40, .relayed),
            (600, .direct, 600, 40, .direct),
            (600, nil, 600, 40, .relayed),
            (620, .direct, 600, 40, .relayed),
            (10, .direct, 10, 0, .direct),
        ] {
            var arrived = mac("desk", age: age)
            arrived.observedAt = now
            arrived.phoneDelivery = route
            let combined = arrived.combined(with: first, at: now)
            XCTAssertEqual(combined.written, now - expectedAge)
            XCTAssertEqual(combined.observedAt, now - expectedRead)
            XCTAssertEqual(combined.phoneDelivery, expectedRoute)
            XCTAssertEqual(combined.offline(at: now), expectedAge > 300)
            let saved = try RemoteStatus.coder().0.encode(combined)
            XCTAssertEqual(try RemoteStatus.coder().1.decode(RemoteStatus.self, from: saved).observedAt, combined.observedAt)
            let outgoing = try combined.encodedReport(delivery: .relayed)
            XCTAssertNil(try RemoteStatus.coder().1.decode(RemoteStatus.self, from: outgoing).observedAt)
        }
    }

    func testShown() {
        let macs = [mac("d", "Desk", age: 31 * 86400), mac("c", "attic", age: 600), mac("b", "Basement"),
                    mac("a", "Annex", age: 20), mac("e", "Basement")]
        // Over 30 days: left out. Online ones first, each part by name as Finder sorts it, then by id.
        XCTAssertEqual(RemoteFolder.shown(macs, at: now).map(\.id), ["a", "b", "e", "c"])
    }
}

final class MetersAcrossMacsTests: XCTestCase {
    func testLocalFileNameStaysLocal() throws {
        var reading = window("credits", 40, updated: -1).forAccount(2)
        reading.source = "example-local-file.json"
        reading.reportedBy = "ignored"
        let status = mac("example", meters: [reading])
        for delivery in [RemoteStatus.PhoneDelivery.direct, .relayed, nil] {
            let data = try status.encodedReport(delivery: delivery)
            let decoded = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
            XCTAssertNil(decoded.meters?.all.first?.source)
            XCTAssertNil(decoded.meters?.all.first?.reportedBy)
            let received = RemoteStatus.merge([], [decoded], now: now)
            XCTAssertEqual(received.first?.reportedBy, status.name)
            XCTAssertEqual(decoded.meters?.all.first?.id, "credits#2")
            XCTAssertEqual(status.meters?.all.first?.source, reading.source)
        }
    }

    func testMerge() {
        struct Case {
            let name: String
            let local: [Meter]
            let remotes: [RemoteStatus]
            /// Each local meter's value and updatedAt (seconds from now) after merging, in order.
            let expect: [(Double, TimeInterval?)]
            var check: (([Meter]) -> Void)? = nil
        }
        let cases: [Case] = [
            Case(name: "account slots merge only their own reports", local: [window("week", 20, updated: -50)],
                 remotes: [mac("a", meters: [window("week", 30, updated: -20).forAccount(2)]),
                           mac("b", meters: [window("week", 45, updated: -5).forAccount(2)])],
                 expect: [(20, -50), (45, -5)]),
            Case(name: "future usage cannot conceal a valid report", local: [],
                 remotes: [mac("a", meters: [window("week", 65, updated: 121)]),
                           mac("b", meters: [window("week", 50, updated: -5)])], expect: [(50, -5)]),
            Case(name: "wrong kind does not mask a compatible report", local: [window("week", 5, updated: -300)],
                 remotes: [mac("a", meters: [window("week", 22, updated: -10)]),
                           mac("b", meters: [window("week", 1, updated: -5, kind: .balance)])], expect: [(22, -10)]),
            Case(name: "no other Macs", local: [window("claude-week", 40, updated: -60)], remotes: [], expect: [(40, -60)]),
            Case(name: "a newer reading elsewhere wins",
                 local: [window("claude-week", 40, updated: -600)],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: -60)])], expect: [(55, -60)]),
            Case(name: "an older reading elsewhere loses",
                 local: [window("claude-week", 40, updated: -60)],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: -600)])], expect: [(40, -60)]),
            Case(name: "a tie keeps this Mac's",
                 local: [window("claude-week", 40, updated: -60)],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: -60)])], expect: [(40, -60)]),
            Case(name: "the newest of several Macs",
                 local: [window("claude-week", 40, updated: -900)],
                 remotes: [mac("s", meters: [window("claude-week", 50, updated: -300)]),
                           mac("t", meters: [window("claude-week", 60, updated: -30)]),
                           mac("u", meters: [window("claude-week", 45, updated: -600)])], expect: [(60, -30)]),
            Case(name: "no time here: any reading with one wins",
                 local: [window("claude-week", 40, updated: nil)],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: -86400)])], expect: [(55, -86400)]),
            Case(name: "no time there: never wins",
                 local: [window("claude-week", 40, updated: nil)],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: nil)])], expect: [(40, nil)]),
            Case(name: "only the same id",
                 local: [window("claude-week", 40, updated: -600), window("claude-session", 10, updated: -600)],
                 remotes: [mac("s", meters: [window("claude-session", 70, updated: -5)])], expect: [(40, -600), (70, -5)]),
            Case(name: "a meter only another Mac has comes after this Mac's",
                 local: [window("claude-week", 40, updated: -60)],
                 remotes: [mac("s", meters: [window("chatgpt-week", 20, updated: -5)])],
                 expect: [(40, -60), (20, -5)]) { m in
                XCTAssertEqual(m.map(\.id), ["claude-week", "chatgpt-week"])
            },
            Case(name: "this Mac has none: the other Macs' meters, the newest of each, in the order met",
                 local: [],
                 remotes: [mac("s", meters: [window("claude-week", 50, updated: -300), window("claude-week-fable", 7, updated: -300)]),
                           mac("t", meters: [window("claude-week", 60, updated: -30)])],
                 expect: [(60, -30), (7, -300)]) { m in
                XCTAssertEqual(m.map(\.id), ["claude-week", "claude-week-fable"])
            },
            Case(name: "another Mac's meter that says no time is left out",
                 local: [window("claude-week", 40, updated: -60)],
                 remotes: [mac("s", meters: [window("chatgpt-week", 20, updated: nil)])], expect: [(40, -60)]),
            Case(name: "a reading of another kind is not the same meter",
                 local: [window("credits", 40, updated: -600, kind: .balance)],
                 remotes: [mac("s", meters: [window("credits", 55, updated: -5)])], expect: [(40, -600)]),
            Case(name: "this Mac's words stay; the newer plan comes along",
                 local: [window("claude-week", 40, updated: -600, plan: "max", label: "本週剩餘")],
                 remotes: [mac("s", meters: [window("claude-week", 55, updated: -60, plan: "ultra", label: "LEFT WEEK")])],
                 expect: [(55, -60)]) { m in
                XCTAssertEqual(m[0].label, "本週剩餘")
                XCTAssertEqual(m[0].plan, "ultra")
            },
            Case(name: "an offline Mac's newer reading still counts",
                 local: [window("claude-week", 40, updated: -3600)],
                 remotes: [mac("s", age: 1800, meters: [window("claude-week", 52, updated: -1800)])], expect: [(52, -1800)]),
        ]
        for c in cases {
            let merged = RemoteStatus.merge(c.local, c.remotes, now: now)
            XCTAssertEqual(merged.count, c.expect.count, c.name)
            for (m, e) in zip(merged, c.expect) {
                XCTAssertEqual(m.value, e.0, c.name)
                XCTAssertEqual(m.updatedAt, e.1.map { now + $0 }, c.name)
            }
            c.check?(merged)
        }
    }
}

/// Which build a Mac runs (RemoteStatus.Build): read from files with and without it, and "behind" between two builds.
final class RemoteStatusBuildTests: XCTestCase {
    func testBuildInFiles() throws {
        let (_, decoder) = RemoteStatus.coder()
        let cases: [(name: String, json: String, build: RemoteStatus.Build?)] = [
            ("before builds were written", #"{"id":"a","name":"A","written":\#(ms)}"#, nil),
            ("with its build", #"{"id":"a","name":"A","written":\#(ms),"build":{"commit":"8154967","date":\#(ms)}}"#,
             RemoteStatus.Build(commit: "8154967", date: now)),
            ("a build of another shape is left out, not the file", #"{"id":"a","name":"A","written":\#(ms),"build":"8154967"}"#, nil),
        ]
        for c in cases {
            let status = try decoder.decode(RemoteStatus.self, from: Data(c.json.utf8))
            XCTAssertEqual(status.build, c.build, c.name)
        }
    }

    func testBehind() {
        let old = RemoteStatus.Build(commit: "aaaaaaa", date: now - 86400)
        let new = RemoteStatus.Build(commit: "bbbbbbb", date: now)
        let dirty = RemoteStatus.Build(commit: "bbbbbbb+", date: now)
        let cases: [(name: String, mac: RemoteStatus.Build, own: RemoteStatus.Build, behind: Bool)] = [
            ("older commit", old, new, true),
            ("same commit", new, new, false),
            ("newer than this Mac", new, old, false),
            ("same commit with changes of its own: same date, not behind", dirty, new, false),
        ]
        for c in cases { XCTAssertEqual(c.mac.behind(c.own), c.behind, c.name) }
    }
}

/// When another Mac's change is worth a prompt redraw (WidgetExporter.presence): it appears or goes, turns offline, or
/// an agent of its starts or stops waiting for you; its numbers alone, or one more agent waiting, are not.
final class RemoteStatusPresenceTests: XCTestCase {
    func testPresence() {
        func feed(_ macs: [RemoteStatus]) -> WidgetFeed {
            var f = WidgetFeed(written: now)
            f.remotes = macs
            return f
        }
        func waiting(_ n: Int, age: TimeInterval = 0) -> RemoteStatus {
            var m = mac("studio", "Studio Mac", age: age)
            m.agents = .init(waiting: n)
            return m
        }
        let cases: [(name: String, before: [RemoteStatus], after: [RemoteStatus], urgent: Bool)] = [
            ("an agent starts waiting", [waiting(0)], [waiting(1)], true),
            ("it is answered", [waiting(1)], [waiting(0)], true),
            ("one more waits", [waiting(1)], [waiting(2)], false),
            ("a newer file, nothing else", [waiting(0, age: 60)], [waiting(0)], false),
            ("it goes offline", [waiting(0)], [waiting(0, age: 3600)], true),
            ("a Mac appears", [], [waiting(0)], true),
        ]
        for c in cases {
            XCTAssertEqual(WidgetExporter.presence(feed(c.before)) != WidgetExporter.presence(feed(c.after)), c.urgent, c.name)
        }
    }
}

final class ReportSummaryTests: XCTestCase {
    func testActivityCoverage() {
        var idle = mac("a")
        idle.agents = .init()
        let absent = mac("b")
        var old = mac("c", age: 86400)
        old.agents = .init(waiting: 1)
        // A Mac that stopped reporting with nothing running (asleep, shut down) leaves nothing out; one that stopped
        // with work under way, or that never shared its activity, does.
        var asleep = mac("d", age: 86400)
        asleep.agents = .init()
        var busy = mac("e", age: 86400)
        busy.agents = .init(working: 2)
        let silent = mac("f", age: 86400)
        let rows: [([RemoteStatus], ReportSummary.ActivityCoverage)] = [
            ([], .unavailable), ([old], .unavailable), ([absent], .unavailable),
            ([idle], .complete), ([idle, absent], .partial), ([idle, old], .partial),
            ([idle, asleep], .complete), ([idle, busy], .partial), ([idle, silent], .partial)
        ]
        for (reports, expected) in rows {
            XCTAssertEqual(ReportSummary(reports, at: now).activityCoverage, expected)
        }
    }

    func testPrivateSummary() {
        var active = mac("a", "Sample workstation")
        active.agents = .init(waiting: 3)
        var delayed = mac("b", age: 86400)
        delayed.agents = .init(waiting: 9)
        let hiddenActivity = mac("c")
        let rows: [([RemoteStatus], [Int])] = [
            ([], [0, 0, 0, 0]), ([active], [1, 0, 3, 1]), ([hiddenActivity], [1, 0, 0, 0]),
            ([delayed], [0, 1, 0, 0]), ([active, delayed, hiddenActivity], [2, 1, 3, 1])
        ]
        for (reports, expected) in rows {
            let s = ReportSummary(reports, at: now)
            XCTAssertEqual([s.recent, s.stale, s.waiting, s.reportingActivity], expected)
        }
    }
}

extension ReportSummaryTests {
    func testPhoneTimelineAgesWithoutNetwork() {
        for (age, interval, expiry) in [(10.0, 60.0, 290.0), (250, 300, 170), (300, 60, 0)] {
            let report = mac("a", age: age, every: interval)
            let dates = RemoteStatus.phoneTimeline([report, report], from: now)
            XCTAssertEqual(dates, Array(Set(dates)).sorted())
            XCTAssertEqual(dates.first, now)
            XCTAssertTrue(dates.contains(now + 1800))
            XCTAssertTrue(dates.contains(now + RemoteStatus.widgetReadHolds + 1))
            XCTAssertTrue(dates.contains(now + expiry + 1))
            XCTAssertTrue(dates.contains(now + expiry + 601))
            XCTAssertFalse(report.offline(at: now + expiry))
            XCTAssertTrue(report.reportDelayed(at: now + expiry + 1))
            XCTAssertFalse(report.reportDelayed(at: now + expiry + 601))
        }
        let many = (0..<100).map { mac(String($0), age: Double($0)) }
        XCTAssertLessThanOrEqual(RemoteStatus.phoneTimeline(many, from: now).count, 32)
    }

    /// Between two reads the widget must not call a Mac silent that was reporting at the last one.
    func testPhoneWidgetJudgesAsOfItsLastRead() {
        let read = now
        let reporting = mac("a", age: 40), silent = mac("b", age: 1200)
        for minutes in [0.0, 6, 14, 30, 60] {
            let at = RemoteStatus.widgetMoment(read: read, at: read + minutes * 60)
            XCTAssertEqual(at, read)
            XCTAssertFalse(reporting.offline(at: at))
            XCTAssertTrue(silent.offline(at: at))
        }
        // Read too long ago, or "read" in the future: the time it is drawn at.
        for (r, n) in [(read, read + 3601), (read + 5, read)] {
            XCTAssertEqual(RemoteStatus.widgetMoment(read: r, at: n), n)
        }
        XCTAssertTrue(reporting.offline(at: RemoteStatus.widgetMoment(read: read, at: read + 3601)))
    }
}

extension ReportSummaryTests {
    func testUsageWindows() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var other = calendar
        other.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let midnight = calendar.startOfDay(for: now)
        let check = midnight + 60
        var sample = mac("a")
        sample.written = check
        sample.tokens = .init(today: 10, week: 40, byAgent: [:], weekByAgent: [:])
        XCTAssertNotNil(sample.currentTokens(at: check, calendar: calendar))
        sample.tokens?.stamp(at: check, calendar: calendar)
        let data = try sample.encodedReport(delivery: .relayed)
        let copy = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
        XCTAssertEqual(copy.currentTokens(at: check, calendar: calendar)?.today, 10)
        XCTAssertNil(copy.currentTokens(at: check, calendar: other))
        XCTAssertNil(copy.currentTokens(at: check + 600, calendar: calendar))
        for delta in [-1.0, 0.0, 50.0] {
            sample.written = midnight + delta
            sample.tokens?.stamp(at: sample.written, calendar: calendar)
            XCTAssertEqual(sample.currentTokens(at: check, calendar: calendar) != nil, delta >= 0)
        }
        sample.tokens?.weekStart = nil
        XCTAssertNil(sample.currentTokens(at: check, calendar: calendar))
        sample.tokens?.stamp(at: check, calendar: calendar)
        sample.tokens?.week = 9
        XCTAssertNil(sample.currentTokens(at: check, calendar: calendar))
    }
}

extension ReportSummaryTests {
    func testUsageCoverage() {
        var good = mac("a")
        good.tokens = .init(today: 10, week: 30, byAgent: ["codex": 7], weekByAgent: ["codex": 20])
        var legacy = good
        legacy.id = "b"
        good.tokens?.stamp(at: now)
        var old = good
        old.id = "c"
        old.written = now - 5000
        var malformed = good
        malformed.id = "d"
        malformed.tokens?.byAgent = ["codex": 8, "claude": 3]
        var overflow = good
        overflow.id = "e"
        overflow.tokens?.week = Int.max
        let total = TokenTotals([good, legacy, old, malformed, overflow, mac("f")], at: now)
        XCTAssertEqual(total.today, 20)
        XCTAssertEqual(total.week, 60)
        XCTAssertEqual(total.byAgent, ["codex": 14])
        XCTAssertEqual(total.weekByAgent, ["codex": 40])
        XCTAssertEqual(total.legacy, 1)
        XCTAssertEqual(total.excluded, 4)
    }
}

extension ReportSummaryTests {
    func testWorkWithPrivateTitles() {
        var privateMac = mac("a", "Sample Mac")
        privateMac.agents = .init(waiting: 3, working: 2, idle: 1)
        var publicMac = mac("b", "Another Mac")
        publicMac.agents = .init(waiting: 1)
        publicMac.sessions = [.init(kind: "codex", name: "Draft", project: "", state: "waiting", since: now - 100)]
        var stale = mac("c", age: 86400)
        stale.agents = .init(waiting: 5)
        let rows = ReportedWork.rows([privateMac, publicMac, stale, mac("d")], at: now)
        XCTAssertEqual(rows.map(\.state), ["waiting", "waiting", "working", "idle"])
        XCTAssertEqual(rows.map(\.count), [1, 3, 2, 1])
        XCTAssertEqual(ReportedWork.total(rows), 7)
        XCTAssertNil(rows[1].detail)
        XCTAssertEqual(rows[1].reported, now)
        XCTAssertEqual(rows[0].detail?.since, now - 100)
    }

    func testWaitingReplays() {
        var tracker = WaitingTracker()
        var sample = mac("a")
        let events: [(Int, Int, Bool)] = [(0, 1, false), (1, 1, false), (2, 2, true), (2, 2, false),
                                          (1, 5, false), (3, 0, false), (4, 1, true)]
        for (time, count, expected) in events {
            sample.written = now + Double(time)
            sample.agents = .init(waiting: count)
            sample.name = "Mac \(time)"
            XCTAssertEqual(tracker.observe([sample], at: now + 5), expected)
            XCTAssertFalse(tracker.observe([], at: now + 5))
        }
        for (time, start, expected) in [(5, 3, false), (6, 3, false), (7, 6, true)] {
            sample.written = now + Double(time)
            sample.sessions = [.init(kind: "codex", name: "Draft \(time)", project: "", state: "waiting",
                                     since: now + Double(start))]
            XCTAssertEqual(tracker.observe([sample], at: now + 8), expected)
        }
    }
}

extension RemoteFolderTests {
    func testAutomaticDiagnosticsExcludeNamesPathsAndErrorText() {
        let pass = RemoteFolder.Scan(macs: [mac("private-id", "private-name")],
                                     downloading: ["private-download"], problems: ["private-file": "private-path"],
                                     listed: true)
        XCTAssertEqual(ShareDiagnostics.scan(pass), "share: reports=1 pending=1 errors=1")
        XCTAssertEqual(ShareDiagnostics.scan(.init()), "share: folder unavailable")
        let failure = NSError(domain: "private-domain", code: 77, userInfo: [NSLocalizedDescriptionKey: "private-cause"])
        for (phone, expected) in [(true, "phone"), (false, "shared")] {
            XCTAssertEqual(ShareDiagnostics.failedWrite(failure, phone: phone), "share: \(expected) write failed code=77")
        }
    }
}

extension RemoteFolderTests {
    @MainActor
    func testFolderSwitchDropsPreviousAndInFlightRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("one")
        let b = root.appendingPathComponent("two")
        for (folder, id) in [(a, "first"), (b, "second")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let report = RemoteStatus(id: id, name: "Example", written: Date())
            try report.encodedReport(delivery: .direct).write(to: folder.appendingPathComponent(id + ".json"))
        }
        let dash = Dashboard(config: Config())
        let reader = ShareReader(dash: dash, ownID: { _ in "own" })
        dash.config.share.folder = a.path
        await withCheckedContinuation { done in reader.refresh { done.resume() } }
        XCTAssertEqual(reader.macs.map(\.id), ["first"])
        var published: [[String]] = []
        reader.changed = { published.append($0.map(\.id)) }
        await withCheckedContinuation { done in
            reader.refresh { done.resume() }
            // The scan finishes on this actor after the folder choice changes.
            dash.config.share.folder = b.path
        }
        XCTAssertEqual(published, [[], ["second"]])
        dash.config.share.folder = root.appendingPathComponent("not-yet-downloaded").path
        await withCheckedContinuation { done in reader.refresh { done.resume() } }
        XCTAssertTrue(reader.macs.isEmpty)
    }
}

extension ReportSummaryTests {
    func testScanAgeIndependentOfReportAge() throws {
        let start = Calendar.current.startOfDay(for: now) + 7200
        let today = LocalDay.of(start)
        let day = DayTokens(agents: ["codex": TokenCount(input: 3, cached: 7, output: 4)])
        let history = TokenHistory(days: [today: day], scanned: start, observedToday: day)
        let measured = try XCTUnwrap(history.report(at: start))
        XCTAssertEqual(measured.today, 14)
        XCTAssertEqual(measured.scanned, start)
        var report = mac("sample")
        report.tokens = measured
        var feed = WidgetFeed()
        feed.tokens = .init(today: 14, byAgent: ["codex": 14, "claude": 0], week: 14, month: 14,
                            allTime: 14, streak: 1, days: [14], todayWeekday: 1, weekStart: 1, scanned: start)
        XCTAssertEqual(feed.tokens?.measuredAgents.map { $0.0 }, ["codex"])
        for (seconds, expected) in [(-31, false), (-30, true), (0, true), (600, true), (601, false), (86400, false)] {
            let check = start + Double(seconds)
            report.written = check
            feed.written = check
            let encoded = try report.encodedReport(delivery: .relayed)
            let copy = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: encoded)
            XCTAssertEqual(history.report(at: check) != nil, expected)
            XCTAssertEqual(copy.currentTokens(at: check) != nil, expected)
            XCTAssertEqual(feed.currentTokens(at: check) != nil, expected)
            XCTAssertEqual(TokenTotals([copy], at: check).excluded, expected ? 0 : 1)
            XCTAssertEqual(ReportCard.tokens.measured(copy, at: check) != nil, expected)
        }
        var revised = history
        revised.observedToday = DayTokens()
        XCTAssertNil(revised.report(at: start))
        revised.days = [:]
        XCTAssertNil(revised.report(at: start))
        revised.days = [today - 1: day]
        XCTAssertEqual(revised.report(at: start)?.week, 14)
        XCTAssertTrue(revised.report(at: start)?.byAgent.isEmpty == true)
        let midnight = Calendar.current.startOfDay(for: start)
        XCTAssertFalse(WidgetFeed.validScan(midnight - 1, written: midnight, at: midnight))
    }

    func testMissingCountsDoNotBecomeZero() throws {
        for (payload, valid) in [
            (#"{"today":5}"#, false), (#"{"today":0}"#, false), (#"{"week":23}"#, false), (#"{"today":null,"week":23}"#, false),
            (#"{"today":"12","week":23}"#, false), (#"{"today":12,"week":"23"}"#, false),
            (#"{"today":12,"week":23,"byAgent":{"codex":"12"}}"#, false),
            (#"{"today":0,"week":23}"#, true), (#"{"today":12,"week":23}"#, true)
        ] {
            let report = #"{"version":1,"id":"lab","name":"Lab","written":\#(Int(now.timeIntervalSince1970 * 1000)),"tokens":\#(payload)}"#
            let sample = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: Data(report.utf8))
            XCTAssertEqual(sample.currentTokens(at: now) != nil, valid, payload)
            XCTAssertEqual(sample.name, "Lab")
        }
    }
}

extension ReportSummaryTests {
    func testPartialUsageBreakdowns() {
        let rows: [([String: Int], Int, Int)] = [
            ([:], 100, 100), (["codex": 30], 100, 70), (["claude": 10, "codex": 30], 40, 0),
            (["": 12, "gemini": 5], 30, 25), (["": 12, "custom": 5], 30, 30), ([:], 0, 0)
        ]
        for (counts, amount, remainder) in rows {
            var sample = mac("sample")
            sample.tokens = .init(today: amount, week: amount + 5, byAgent: counts, weekByAgent: counts)
            let total = TokenTotals([sample], at: now)
            for week in [false, true] {
                let parts = total.agents(week: week)
                XCTAssertEqual(parts.map(\.tokens).reduce(0, +), amount + (week ? 5 : 0))
                XCTAssertEqual(parts.first(where: { $0.agent.isEmpty })?.tokens ?? 0, remainder + (week ? 5 : 0))
            }
        }
    }

    func testTimelineExpiresScansBeforeNextReport() {
        let midnight = Calendar.current.startOfDay(for: now)
        let start = midnight - 301
        var feed = WidgetFeed()
        feed.written = start
        feed.tokens = .init(today: 5, byAgent: [:], week: 20, month: 20, allTime: 20, streak: 1,
                            days: [5], todayWeekday: 2, weekStart: 1, scanned: start - 511)
        var sample = mac("sample")
        sample.written = start
        sample.tokens = .init(today: 5, week: 20, byAgent: [:], weekByAgent: [:])
        sample.tokens?.scanned = start - 441
        feed.remotes = [sample]
        for legacy in [false, true] {
            let dates = WidgetSchedule.dates(from: start, feed: feed, legacyClock: legacy)
            for boundary in [start + 90, start + 160, midnight] { XCTAssertTrue(dates.contains(boundary)) }
        }
    }
}

extension ReportSummaryTests {
    func testUnknownUsageKeysStayLocal() throws {
        var sample = mac("example")
        let label = "private-workspace-example"
        sample.tokens = .init(today: 25, week: 100, byAgent: [label: 15, "codex": 10],
                              weekByAgent: [label: 65, "codex": 35])
        let (encoder, decoder) = RemoteStatus.coder()
        let legacy = try decoder.decode(RemoteStatus.self, from: encoder.encode(sample))
        XCTAssertEqual(legacy.tokens?.byAgent, ["codex": 10])
        for path in [RemoteStatus.PhoneDelivery.direct, .relayed, nil] {
            let data = try sample.encodedReport(delivery: path)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(label))
            let copy = try decoder.decode(RemoteStatus.self, from: data)
            let totals = TokenTotals([copy], at: now)
            XCTAssertEqual(totals.today, 25)
            XCTAssertEqual(totals.week, 100)
            XCTAssertEqual(totals.agents(week: false).last?.tokens, 15)
            XCTAssertEqual(totals.agents(week: true).last?.tokens, 65)
        }
        XCTAssertEqual(sample.tokens?.byAgent[label], 15)
        sample.tokens?.byAgent[label] = 16
        XCTAssertNil(sample.sanitized().tokens)
        XCTAssertNil(sample.currentTokens(at: now))
    }
}

extension ReportSummaryTests {
    func testConsistentActivityEvidence() {
        let cases: [(RemoteStatus.Agents?, [String], Int, Int, Int)] = [
            (nil, ["waiting", "working"], 1, 2, 2),
            (.init(waiting: 3, working: 2), ["waiting"], 3, 5, 1),
            (.init(waiting: 1), ["waiting", "waiting"], 1, 1, 0),
            (.init(working: 1), ["waiting"], 0, 1, 0),
            (.init(waiting: -1), ["waiting"], 0, 0, 0),
            (.init(waiting: Int.max, done: 1), [], 0, 0, 0),
            (nil, ["unexpected", "failed"], 0, 2, 2),
        ]
        for (counts, states, waiting, total, named) in cases {
            var sample = mac("a")
            sample.agents = counts
            sample.sessions = states.map {
                .init(kind: "codex", name: "Sample", project: "", state: $0, since: now - 10)
            }
            let rows = ReportedWork.rows([sample], at: now)
            XCTAssertEqual(ReportSummary([sample], at: now).waiting, waiting)
            XCTAssertEqual(ReportedWork.total(rows.filter { $0.state == "waiting" }), waiting)
            XCTAssertEqual(ReportedWork.total(rows), total)
            XCTAssertEqual(rows.compactMap(\.detail).count, named)
            XCTAssertFalse(rows.contains { $0.state == "unexpected" })
            var tracker = WaitingTracker()
            XCTAssertFalse(tracker.observe([], at: now))
            XCTAssertEqual(tracker.observe([sample], at: now), waiting > 0)
        }
    }
}

extension ReportSummaryTests {
    func testPhoneCacheIsolationAndReportAge() {
        let current = PhoneReportScope(generation: Data([1]), demo: false)
        let previous = PhoneReportScope(generation: Data([2]), demo: false)
        let demo = PhoneReportScope(generation: Data([1]), demo: true)
        let rows: [(PhoneReportScope?, Double, Bool)] = [
            (current, 0, true), (current, 3600, true), (current, RemoteStatus.forgetAfter, false),
            (current, -121, false), (previous, 0, false), (demo, 0, false), (nil, 0, false)
        ]
        for (source, age, kept) in rows {
            let cached = mac("sample", age: age)
            let result = current.reports([], cached: [cached], from: source, at: now)
            XCTAssertEqual(result.first, kept ? cached : nil)
        }
        XCTAssertFalse(demo.accepts(demo))
        XCTAssertFalse(current.accepts(previous))
        XCTAssertFalse(current.accepts(demo))
    }

    func testLatePhoneReadsCannotResurrectRedactedDetails() {
        let scope = PhoneReportScope(generation: Data([3]), demo: false)
        var old = mac("a", age: 60)
        old.sessions = [.init(kind: "codex", name: "Example", project: "Sample", state: "waiting", since: now - 90)]
        let fresh = mac("a")
        for (incoming, stored) in [([old], [fresh]), ([fresh], [old]), ([old, fresh], []), ([], [fresh, old])] {
            let result = scope.reports(incoming, cached: stored, from: scope, at: now)
            XCTAssertEqual(result, [fresh])
            XCTAssertEqual(ReportSummary(result, at: now).waiting, 0)
        }
    }
}

extension ReportSummaryTests {
    func testPhoneReconnectCadence() {
        for (age, configured, downloading, due) in [
            (59.0, false, true, false), (60, false, false, true), (60, false, true, true),
            (14, true, false, false), (15, true, false, true),
            (2, true, true, false), (3, true, true, true), (-3600, false, false, true)
        ] {
            var retry = ReportRetry()
            retry.record(pending: configured && downloading, at: now - age)
            XCTAssertEqual(retry.due(at: now, normal: configured ? 15 : 60), due)
        }
    }
}

extension ReportSummaryTests {
    func testAnonymousWorkOutcomesSurviveRelay() throws {
        let states = ["failed", "failed", "interrupted", "replyEnded", "cancelled", "unknown", "waiting", "done"]
        var counts = RemoteStatus.Agents()
        for state in states { counts.record(state) }
        XCTAssertEqual(counts.other, 6)
        var sample = mac("example")
        sample.agents = counts
        for delivery in [RemoteStatus.PhoneDelivery.direct, .relayed] {
            let data = try sample.encodedReport(delivery: delivery)
            let decoded = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
            XCTAssertNil(decoded.sessions)
            let rows = ReportedWork.rows([decoded], at: now)
            XCTAssertTrue(rows.allSatisfy { $0.detail == nil })
            XCTAssertEqual(ReportedWork.total(rows), states.count)
            for state in Set(states) {
                XCTAssertEqual(rows.first { $0.state == state }?.count, states.filter { $0 == state }.count)
            }
        }
        for value in [nil, -1, Int.max] as [Int?] {
            sample.agents?.outcomes = value.map { .init(failed: $0) }
            let rows = ReportedWork.rows([sample], at: now)
            XCTAssertEqual(rows.first { $0.state == "unknown" }?.count, 6)
            XCTAssertEqual(ReportedWork.total(rows), states.count)
        }
    }

    func testCompactSessionGroups() {
        for (states, expected, totals) in [
            (["failed", "idle"], ["failed"], [1]),
            (["replyEnded", "cancelled"], ["replyEnded", "cancelled"], [1, 1]),
            (["future", "interrupted", "failed"], ["failed", "interrupted", "unknown"], [1, 1, 1]),
            (["waiting", "failed", "working", "done", "waiting", "interrupted"], ["waiting", "failed", "other"], [2, 1, 3]),
            (["idle"], [], [])
        ] {
            let sessions = states.map { WidgetFeed.Session(kind: "example", name: "", project: "", state: $0, since: now) }
            let groups = WidgetFeed.Session.summary(sessions)
            XCTAssertEqual(groups.map { $0.0 }, expected)
            XCTAssertEqual(groups.map { $0.1 }, totals)
        }
    }

    func testAbsentActivityCannotConfirmZeroOrRepeatAnAlert() throws {
        let payloads = ["{}", #"{"waiting":null}"#, #"{"unrecognized":1}"#, #"{"outcomes":{}}"#]
        for payload in payloads {
            let raw = #"{"id":"example","name":"Example","written":\#(Int(now.timeIntervalSince1970 * 1000)),"agents":\#(payload)}"#
            let sample = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: Data(raw.utf8))
            XCTAssertNil(sample.reportedActivity)
            XCTAssertEqual(ReportSummary([sample], at: now).reportingActivity, 0)
            var tracker = WaitingTracker()
            var active = sample
            active.written = now - 1
            active.agents = .init(waiting: 1)
            XCTAssertFalse(tracker.observe([active], at: now))
            XCTAssertFalse(tracker.observe([sample], at: now))
            active.written = now + 1
            XCTAssertFalse(tracker.observe([active], at: now + 1))
        }
    }
}

extension ReportSummaryTests {
    func testDailyCountsFitInsideWeeklyBreakdowns() throws {
        let rows: [(Int, Int, [String: Int], [String: Int], Bool)] = [
            (10, 9, [:], [:], false),
            (10, 20, ["codex": 7], ["codex": 6], false),
            (10, 20, ["codex": 7], ["claude": 13], true),
            (10, 20, ["codex": 7], ["claude": 14], false),
            (10, 20, ["codex": 3, "gemini": 4], ["claude": 14], false),
            (10, 20, ["codex": 7], [:], true),
            (10, 20, [:], ["claude": 20], true),
            (0, 20, [:], ["claude": 20], true),
            (Int.max, Int.max, ["codex": Int.max], ["claude": 1], false),
            (Int.max, Int.max, ["codex": Int.max], ["codex": Int.max], true)
        ]
        for (day, week, todayByTool, weekByTool, valid) in rows {
            var sample = mac("example")
            sample.tokens = .init(today: day, week: week, byAgent: todayByTool, weekByAgent: weekByTool)
            XCTAssertEqual(sample.currentTokens(at: now) != nil, valid)
            XCTAssertEqual(TokenTotals([sample], at: now).excluded, valid ? 0 : 1)
            let data = try sample.encodedReport(delivery: .relayed)
            let received = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
            XCTAssertEqual(received.tokens != nil, valid)
        }
    }

    func testLocalTokenWindowsAreNested() {
        for (today, week, month, all, count, valid) in [
            (2, 4, 6, 8, 2, true), (2, 4, 6, 8, 1, true), (2, 4, 6, 8, 3, false),
            (2, 4, 6, 8, -1, false), (3, 2, 6, 8, 1, false), (1, 4, 3, 8, 1, false),
            (1, 4, 8, 7, 1, false), (-1, 4, 8, 8, 0, false)
        ] {
            var feed = WidgetFeed(written: now)
            feed.tokens = .init(today: today, byAgent: ["codex": count], week: week, month: month, allTime: all,
                                streak: 0, days: [], todayWeekday: 1, weekStart: 1)
            XCTAssertEqual(feed.currentTokens(at: now) != nil, valid)
        }
    }
}

final class PhoneWidgetPrivacyTests: XCTestCase {
    private func sample() -> RemoteStatus {
        var limit = window("example-account", 98, updated: -1, plan: "example-plan")
        limit.source = "example-file"
        var m = mac("example-device", "Sample Mac", meters: [limit])
        m.sessions = [.init(kind: "codex", name: "private title", project: "private project",
                            state: "working", since: now - 20)]
        m.tokens = .init(today: 50, week: 75, byAgent: [:], weekByAgent: [:])
        m.battery = .init(level: 0.5, charging: false, onPower: false, minutesLeft: 42, lowPower: true)
        m.system = .init(cpu: 0.2, cores: 12, load: 3, temperature: 60, thermal: 1, memoryUsed: 4,
                         memoryTotal: 8, pressure: 1, swapUsed: 2, download: 300, upload: 17,
                         volumes: [.init(name: "private volume", isInternal: true, total: 200, free: 80)],
                         cpuHistory: [0.2], memoryHistory: [0.5], temperatureHistory: [60], top: [])
        m.build = .init(commit: "example", date: now)
        return m
    }

    func testLimitedTimelinePayloads() throws {
        let first = sample()
        let fleet = [first, mac("b"), mac("c"), mac("d"), mac("e")]
        let sizes: [(PhoneWidgetContent.Surface, Int)] = [(.accessory, 0), (.small, 1), (.medium, 3), (.large, 4)]
        for (surface, count) in sizes {
            switch PhoneWidgetContent(visible: fleet, at: now, surface: surface) {
            case .accessory(let summary):
                XCTAssertEqual(count, 0)
                XCTAssertEqual(summary.recent, 5)
                XCTAssertEqual(summary.reportingActivity, 1)
                XCTAssertEqual(summary.activityCoverage, .partial)
            case .home(let rows, let waiting, let meter):
                XCTAssertEqual(rows.count, count)
                XCTAssertEqual(waiting, 0)
                let row = try XCTUnwrap(rows.first)
                XCTAssertNil(row.sessions)
                XCTAssertNil(row.tokens)
                XCTAssertNil(row.build)
                XCTAssertNil(row.meters)
                XCTAssertNil(row.battery?.minutesLeft)
                XCTAssertEqual(row.system?.reportedMemory, 0.5)
                XCTAssertEqual(row.system?.volumes.count, 0)
                XCTAssertNil(row.system?.download)
                XCTAssertEqual(row.system?.cpuHistory.count, 0)
                XCTAssertEqual(row.agents?.working, surface == .small ? 1 : 0)
                XCTAssertEqual(meter?.value, surface == .large ? 98 : nil)
                XCTAssertNil(meter?.source)
                XCTAssertNil(meter?.reportedBy)
                XCTAssertNil(meter?.plan)
                XCTAssertNotEqual(meter?.id, "example-account")
            }
        }
        let waiting = (0..<5).map { i in
            var m = first
            m.id = "device-\(i)"
            m.agents = .init(waiting: 1)
            return m
        }
        for (surface, count) in sizes {
            switch PhoneWidgetContent(visible: waiting, at: now, surface: surface) {
            case .accessory(let summary): XCTAssertEqual(summary.waiting, 5)
            case .home(let rows, let total, let meter):
                XCTAssertNil(meter)
                XCTAssertEqual(total, 5)
                XCTAssertEqual(rows.count, surface == .small ? 2 : count)
                if surface == .small { XCTAssertNil(rows.first?.system) }
            }
        }
    }

    func testWithdrawnFieldsTriggerRefreshAndStayRemoved() throws {
        let scope = PhoneReportScope(generation: Data([1]), demo: false)
        let original = sample()
        let removals: [(inout RemoteStatus) -> Void] = [
            { $0.sessions = nil }, { $0.tokens = nil }, { $0.meters = nil },
            { $0.battery = nil }, { $0.system = nil }, { $0.name = "Renamed" }
        ]
        for remove in removals {
            var next = original
            next.written = now + 1
            remove(&next)
            for exact in [true, false] {
                XCTAssertNotEqual(WidgetReportPresence(original, at: now, exactWaiting: exact),
                                  WidgetReportPresence(next, at: now, exactWaiting: exact))
            }
            let updated = scope.reports([next], cached: [original], from: scope, at: now + 1)
            XCTAssertEqual(updated, [next])
            XCTAssertEqual(scope.reports([original], cached: updated, from: scope, at: now + 2), [next])
        }
    }
}

final class UsageGapTests: XCTestCase {
    func testReportReasonsSurviveRelayAndRespectSharingChoice() throws {
        let clock = Calendar.current.startOfDay(for: now) + 3600
        let day = LocalDay.of(clock)
        let counts = DayTokens(agents: ["codex": TokenCount(input: 9)])
        let cases: [(TokenHistory?, RemoteStatus.UsageGap?, Int?)] = [
            (nil, nil, nil),
            (.init(scanned: clock, observedToday: .init()), .noRecords, nil),
            (.init(scanned: clock, unreadLogs: 1), .incomplete, nil),
            (.init(scanned: clock, unreadFolders: 2), .incomplete, nil),
            (.init(days: [day: counts], scanned: clock, observedToday: .init()), .unverified, nil),
            (.init(days: [day: counts], scanned: clock, observedToday: counts), nil, 9),
            (.init(days: [day - 1: counts], scanned: clock, observedToday: .init()), nil, 0)
        ]
        var report = RemoteStatus(id: "sample", name: "Example", written: clock)
        for (index, row) in cases.enumerated() {
            report.includeUsage(row.0)
            let bytes = try Config.Share().outgoing(report).encodedReport(delivery: .relayed)
            let copy = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: bytes)
            XCTAssertEqual(copy.currentUsageGap(at: clock), row.1, "case \(index)")
            XCTAssertEqual(copy.currentTokens(at: clock)?.today, row.2, "case \(index)")
            XCTAssertNil(copy.currentUsageGap(at: clock + 86400))
            var options = Config.Share()
            options.usage = false
            let hidden = try options.outgoing(report).encodedReport(delivery: .direct)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: hidden) as? [String: Any])
            XCTAssertNil(fields["usageGap"])
            XCTAssertNil(fields["tokens"])
        }
        for text in ["scanning", "unknown", ""] {
            let bytes = Data(#"{"name":"Sample","written":1800000000000,"usageGap":"\#(text)"}"#.utf8)
            let decoded = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: bytes)
            XCTAssertEqual(decoded.currentUsageGap(at: now), text == "scanning" ? .scanning : nil)
        }
    }
}

extension ReportSummaryTests {
    func testRetryIsBoundedResetsAndSurvivesClockChanges() {
        for normal in [15.0, 60.0] {
            var schedule = ReportRetry()
            XCTAssertTrue(schedule.due(at: now, normal: normal))
            for delay in [3.0, 6, 12, 24, 48, 60, 60] {
                schedule.record(pending: true, at: now)
                XCTAssertFalse(schedule.due(at: now + min(normal, delay) - 0.1, normal: normal))
                XCTAssertTrue(schedule.due(at: now + min(normal, delay), normal: normal))
                XCTAssertTrue(schedule.due(at: now - 1, normal: normal))
            }
            schedule.record(pending: false, at: now)
            XCTAssertFalse(schedule.due(at: now + normal - 1, normal: normal))
            schedule.record(pending: true, at: now)
            XCTAssertTrue(schedule.due(at: now + 3, normal: normal))
        }
    }

    func testAmbiguousActivityAndClockCorrection() {
        var active = mac("a")
        active.agents = .init(waiting: 1)
        var tracker = WaitingTracker()
        XCTAssertFalse(tracker.observe([active], at: now))
        var gap = active
        gap.written = now + 1
        gap.agents = .init()
        gap.agents?.record("unknown")
        XCTAssertEqual(ReportSummary([gap], at: now + 1).activityCoverage, .partial)
        XCTAssertFalse(tracker.observe([gap], at: now + 1))
        active.written = now + 2
        XCTAssertFalse(tracker.observe([active], at: now + 2))
        var idle = mac("a", age: 3600)
        idle.agents = .init()
        idle.agents?.record("replyEnded")
        XCTAssertEqual(ReportSummary([idle], at: idle.written).activityCoverage, .complete)
        XCTAssertFalse(tracker.observe([idle], at: idle.written))
        active.written = idle.written + 1
        XCTAssertTrue(tracker.observe([active], at: active.written))
    }

    func testDamagedCountsDoNotBecomeActivityOrZeroUsage() throws {
        var sample = mac("a")
        sample.sessions = [.init(kind: "codex", name: "", project: "", state: "waiting", since: now)]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteStatus.coder().0.encode(sample)) as? [String: Any])
        for counts: Any in [NSNull(), ["waiting": "bad"], [:] as [String:Int]] {
            object["agents"] = counts
            object["tokens"] = ["today": 11, "week": 10]
            let data = try JSONSerialization.data(withJSONObject: object)
            let received = try RemoteStatus.coder().1.decode(RemoteStatus.self, from: data)
            XCTAssertEqual(received.reportedActivity?.waiting, counts is NSNull ? 1 : nil)
            XCTAssertNil(received.currentTokens(at: now))
            XCTAssertEqual(received.currentUsageGap(at: now), .unverified)
        }
    }

    func testWidgetRedrawForPhaseAndCoverage() {
        let idle = RemoteStatus(id: "a", name: "Example", written: now, agents: .init())
        for exact in [true, false] {
            func key(_ m: RemoteStatus, _ date: Date) -> WidgetReportPresence {
                WidgetReportPresence(m, at: date, exactWaiting: exact)
            }
            for state in ["unknown", "working"] {
                var changed = idle
                changed.agents?.record(state)
                XCTAssertNotEqual(key(changed, now), key(idle, now))
            }
            XCTAssertNotEqual(key(idle, now + idle.offlineAfter + 1), key(idle, now + idle.offlineAfter + 601))
        }
    }
}
