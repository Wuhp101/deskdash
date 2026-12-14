import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for deskdash Widgets.app's first run (Sources/deskdash/FirstRun.swift): when the welcome shows,
// what detection finds in made-up home folders, the app's links, and the Claude status line key.

final class FirstRunTests: XCTestCase {
    func testWelcomeRule() {
        struct Case {
            let name: String
            let config: String?
            var pages = false
            var welcomed = false
            let welcome: Bool
        }
        let cases: [Case] = [
            Case(name: "no config file", config: nil, welcome: true),
            Case(name: "empty file", config: "", welcome: true),
            Case(name: "empty object", config: "{}", welcome: true),
            Case(name: "as scripts/build-widget.sh makes it",
                 config: "// deskdash widgets on this Mac. Every key is optional: see config.example.json.\n{}\n", welcome: true),
            Case(name: "spaced empty object with comments", config: "  // a\n{\n  // b\n}\n", welcome: true),
            Case(name: "a language chosen", config: #"{"language": "en"}"#, welcome: false),
            Case(name: "a place chosen", config: "{\n  \"weather\": { \"place\": \"Taipei\" }\n}", welcome: false),
            Case(name: "a value with // in it", config: #"{"photos": {"folder": "//Volumes/x"}}"#, welcome: false),
            Case(name: "text that does not parse is someone's", config: "{ weather: ", welcome: false),
            Case(name: "pages chosen, no config", config: nil, pages: true, welcome: false),
            Case(name: "welcomed, no config", config: nil, welcomed: true, welcome: false),
            Case(name: "welcomed, empty config", config: "{}", welcomed: true, welcome: false),
            Case(name: "everything set", config: #"{"clock": {"use24h": false}}"#, pages: true, welcomed: true, welcome: false),
        ]
        for c in cases {
            XCTAssertEqual(FirstRun.needed(configText: c.config, pagesChosen: c.pages, welcomed: c.welcomed), c.welcome, c.name)
        }
    }

    /// Made-up home folders, each a tree of empty folders and files, and what detection makes of them.
    func testDetection() throws {
        struct Case {
            let name: String
            let folders: [String]
            var files: [String: String] = [:]
            var executables: [String] = []
            var battery = false
            let expect: (inout Detection) -> Void
        }
        let cases: [Case] = [
            Case(name: "empty home", folders: [], expect: { _ in }),
            Case(name: "only Codex", folders: [".codex/sessions"], expect: { $0.codex = [".codex"] }),
            Case(name: "Codex and a home beside it", folders: [".codex", ".codex-paperclip/sessions", ".codex-old", ".codexx/sessions"],
                 expect: { $0.codex = [".codex", ".codex-paperclip"] }),
            Case(name: "a Codex home beside it alone", folders: [".codex-work/sessions"], expect: { $0.codex = [".codex-work"] }),
            Case(name: "Claude Code's transcripts", folders: [".claude/projects"], expect: { $0.claudeCode = true }),
            Case(name: "Claude Code's session registry", folders: [".claude/sessions"], expect: { $0.claudeCode = true }),
            Case(name: "an empty ~/.claude is not Claude Code", folders: [".claude"], expect: { _ in }),
            Case(name: "the claude command", folders: [".claude/projects"], executables: [".local/bin/claude"],
                 expect: { $0.claudeCode = true; $0.claudeCommand = true }),
            Case(name: "a claude file that does not run", folders: [], files: [".local/bin/claude": ""], expect: { _ in }),
            Case(name: "the desktop app", folders: [".claude/projects", "Applications/Claude.app"],
                 expect: { $0.claudeCode = true; $0.claudeApp = true }),
            Case(name: "deskdash's status line", folders: [".claude/projects"],
                 files: [".claude/settings.json": #"{"statusLine": {"type": "command", "command": "/x/hooks/claude-statusline.sh"}}"#],
                 expect: { $0.claudeCode = true; $0.statusLine = true }),
            Case(name: "someone else's status line", folders: [".claude/projects"],
                 files: [".claude/settings.json": #"{"model": "x", "statusLine": {"type": "command", "command": "~/bin/line.sh"}}"#],
                 expect: { $0.claudeCode = true; $0.otherStatusLine = "~/bin/line.sh" }),
            Case(name: "settings without a status line", folders: [".claude/projects"],
                 files: [".claude/settings.json": #"{"model": "x"}"#], expect: { $0.claudeCode = true }),
            Case(name: "settings that do not parse", folders: [".claude/projects"],
                 files: [".claude/settings.json": "{ statusLine"], expect: { $0.claudeCode = true }),
            Case(name: "Gemini and Muse", folders: [".gemini", ".local/share/muse"], expect: { $0.gemini = true; $0.muse = true }),
            Case(name: "a .gemini file is not Gemini", folders: [], files: [".gemini": ""], expect: { _ in }),
            Case(name: "players", folders: ["Applications/Music.app", "Applications/Spotify.app"],
                 expect: { $0.music = true; $0.spotify = true }),
            Case(name: "a battery", folders: [], battery: true, expect: { $0.battery = true }),
            Case(name: "everything",
                 folders: [".claude/projects", ".claude/sessions", "Applications/Claude.app", ".codex/sessions", ".codex-paperclip/sessions",
                           ".gemini", ".local/share/muse", "Applications/Music.app", "Applications/Spotify.app"],
                 files: [".claude/settings.json": #"{"statusLine": {"command": "sh /a/claude-statusline.sh"}}"#],
                 executables: [".local/bin/claude"], battery: true,
                 expect: {
                     $0 = Detection(claudeCode: true, claudeCommand: true, claudeApp: true, statusLine: true, otherStatusLine: nil,
                                    codex: [".codex", ".codex-paperclip"], gemini: true, muse: true, music: true, spotify: true,
                                    battery: true, jq: false)
                 }),
        ]
        let fm = FileManager.default
        for c in cases {
            let home = fm.temporaryDirectory.appendingPathComponent("deskdash-home-\(UUID().uuidString)").path
            defer { try? fm.removeItem(atPath: home) }
            try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
            for f in c.folders { try fm.createDirectory(atPath: home + "/" + f, withIntermediateDirectories: true) }
            for (f, text) in c.files.merging(Dictionary(uniqueKeysWithValues: c.executables.map { ($0, "#!/bin/sh\n") }), uniquingKeysWith: { a, _ in a }) {
                try fm.createDirectory(atPath: (home + "/" + f as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/" + f))
            }
            for f in c.executables { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/" + f) }
            let places = Detection.places(home: home, trial: true)
            let found = Detection.scan(home: home, apps: places.apps, bins: places.bins, battery: c.battery, jq: false)
            var expected = Detection()
            c.expect(&expected)
            XCTAssertEqual(found, expected, c.name)
        }
    }

    func testClaudeWhere() {
        // (command, app, transcripts) → terminal?
        let rows: [(Bool, Bool, Bool, Bool)] = [
            (false, false, false, false), (true, false, false, true), (false, true, false, false), (false, false, true, true),
            (false, true, true, false), (true, true, true, true),
        ]
        for (command, app, code, terminal) in rows {
            let d = Detection(claudeCode: code, claudeCommand: command, claudeApp: app)
            XCTAssertEqual(d.claudeTerminal, terminal, "command \(command) app \(app) transcripts \(code)")
            XCTAssertEqual(d.claude, command || app || code)
        }
    }

    func testRealPlaces() {
        let p = Detection.places(home: "/Users/x", trial: false)
        XCTAssertEqual(p.apps, ["/Applications", "/System/Applications", "/Users/x/Applications"])
        XCTAssertTrue(p.bins.contains("/opt/homebrew/bin"))
        XCTAssertEqual(Detection.places(home: "/tmp/h", trial: true).apps, ["/tmp/h/Applications"])
    }

    func testDockControls() {
        for (x, y, expected) in [(-56, 30, -1), (0, 30, 0), (56, 30, 1), (-100, 30, 1), (0, 72, 1), (0, 0, 1)] {
            XCTAssertEqual(DockControls.step(x: CGFloat(x), fromBottom: CGFloat(y)), expected)
        }
    }

    func testMobileWidgetRoutes() throws {
        let rows: [(String, PhoneRoute?)] = [
            ("agents", .agents), ("overview", .overview), ("device?id=demo-air", .device("demo-air")),
            ("agents?name=sample", nil), ("overview#sample", nil), ("alerts", nil),
            ("device?id=one&id=two", nil), ("device?id=../one", nil), ("device?id=%2F", nil),
            ("device?id=", nil), ("user@device?id=one", nil), ("device?id=one#title", nil)
        ]
        for (suffix, expected) in rows {
            let url = try XCTUnwrap(URL(string: "deskdash-phone://" + suffix))
            XCTAssertEqual(PhoneRoute(url: url), expected, suffix)
            if let expected { XCTAssertEqual(expected.url, url) }
            XCTAssertNil(PhoneRoute(url: try XCTUnwrap(URL(string: "deskdash-widgets://" + suffix))))
        }
    }

    func testDeviceLinksSelectOnlyOneIdentifier() {
        let cases: [(String, String?)] = [
            ("deskdash-widgets://device?id=demo-mini", "demo-mini"),
            ("deskdash-widgets://device?id=12AB_cd", "12AB_cd"),
            ("deskdash-phone://device?id=mini", nil),
            ("deskdash-widgets://device?id=one&id=two", nil),
            ("deskdash-widgets://device/path?id=one", nil),
            ("deskdash-widgets://device?id=%2Fetc", nil),
            ("deskdash-widgets://device?id=", nil),
            ("deskdash-widgets://device?id=one#other", nil),
            ("deskdash-widgets://device?id=" + String(repeating: "x", count: 129), nil)
        ]
        for (raw, id) in cases {
            XCTAssertEqual(DeviceLink(url: URL(string: raw)!)?.id, id, raw)
            if let id { XCTAssertEqual(DeviceLink(url: DeviceLink(id).url)?.id, id) }
        }
    }

    func testRoutes() {
        let cases: [(String, AppRoute?)] = [
            ("deskdash-widgets://settings", .settings(tab: nil)),
            ("deskdash-widgets://settings/", .settings(tab: nil)),
            ("deskdash-widgets://settings/meters", .settings(tab: "meters")),
            ("deskdash-widgets://settings/Photos", .settings(tab: "photos")),
            ("DESKDASH-WIDGETS://Settings/agents", .settings(tab: "agents")),
            ("deskdash-widgets://welcome", .welcome(step: nil)),
            ("deskdash-widgets://welcome/feeder", .welcome(step: "feeder")),
            ("deskdash-widgets://welcome/limits", .welcome(step: "limits")),
            ("deskdash-widgets://welcome/nowhere", .welcome(step: nil)),
            ("deskdash-widgets://elsewhere", nil),
            ("https://settings/meters", nil),
        ]
        for (text, route) in cases {
            XCTAssertEqual(AppRoute.parse(URL(string: text)!), route, text)
        }
        for route in [AppRoute.settings(tab: nil), .settings(tab: "boards"), .welcome(step: nil), .welcome(step: "place")] {
            XCTAssertEqual(AppRoute.parse(route.url), route, route.url.absoluteString)
        }
    }

    func testStatusLineLines() {
        let line = ClaudeSetup.statusLineJSON(script: "/Users/a b/.local/state/deskdash/hooks/claude-statusline.sh")
        let object = try? JSONSerialization.jsonObject(with: Data(("{" + line + "}").utf8)) as? [String: Any]
        XCTAssertEqual(ClaudeSetup.statusLineCommand(Data(("{" + line + "}").utf8)), "/Users/a b/.local/state/deskdash/hooks/claude-statusline.sh")
        XCTAssertEqual((object?["statusLine"] as? [String: Any])?["type"] as? String, "command")
        XCTAssertTrue(ClaudeSetup.isDeskdash("/opt/deskdash/hooks/claude-statusline.sh"))
        XCTAssertFalse(ClaudeSetup.isDeskdash("~/bin/statusline.sh"))
        let quoted = ClaudeSetup.statusLineJSON(script: #"/x/"q"\.sh"#)
        XCTAssertEqual(ClaudeSetup.statusLineCommand(Data(("{" + quoted + "}").utf8)), #"/x/"q"\.sh"#)
        XCTAssertTrue(ClaudeSetup.claudeMD(script: "/h/claude-usage.sh").contains("`/h/claude-usage.sh`"))
        XCTAssertEqual(ClaudeSetup.next("~/bin/line.sh --x"), "#!/bin/sh\n# The status line Claude Code ran before deskdash's.\nexec ~/bin/line.sh --x\n")
    }

    /// DESKDASH_HOME moves everything the welcome reads and writes; the mark lands beside pages.json there.
    func testTrialHome() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("deskdash-trial-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: home); unsetenv("DESKDASH_HOME") }
        setenv("DESKDASH_HOME", home, 1)
        XCTAssertEqual(WidgetFeed.home, home)
        XCTAssertTrue(FirstRun.trial)
        XCTAssertTrue(FirstRun.needed())
        FirstRun.markDone()
        XCTAssertTrue(fm.fileExists(atPath: home + "/.local/state/deskdash/widgets/welcomed"))
        XCTAssertFalse(FirstRun.needed())
        XCTAssertEqual(ClaudeSetup.hooks.path, home + "/.local/state/deskdash/hooks")
        unsetenv("DESKDASH_HOME")
        XCTAssertFalse(FirstRun.trial)
        XCTAssertNotEqual(WidgetFeed.home, home)
    }
}
