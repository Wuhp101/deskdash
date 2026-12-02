import Foundation
import XCTest

@testable import deskdash

// Table-driven cases for the Meters tab's choices (MeterPrefs in Sources/deskdash/Meter.swift): what the widgets draw
// after hiding, ordering, renaming and choosing the small sizes' meter. Every meter here is made up.

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func m(_ id: String, _ group: String?, used: Double, name: String? = nil, label: String? = nil) -> Meter {
    Meter(id: id, name: name ?? group ?? id, label: label ?? id, kind: .window, value: used, limit: nil, unit: "%",
          resetsAt: nil, windowSeconds: nil, updatedAt: now, group: group, plan: nil, warnBelow: nil, critBelow: nil)
}

/// Claude's two windows, ChatGPT's two, and two files of their own: OpenRouter (90% used: tightest) and Gemini.
private let meters = [
    m("claude-5h", "claude", used: 10, name: "Claude"), m("claude-week", "claude", used: 60, name: "Claude"),
    m("chatgpt-5h", "chatgpt", used: 20, name: "ChatGPT · Codex"), m("chatgpt-week", "chatgpt", used: 50, name: "ChatGPT · Codex"),
    m("gemini", nil, used: 40), m("openrouter", nil, used: 90),
]

final class MeterPrefsTests: XCTestCase {
    struct Case {
        let name: String
        let prefs: MeterPrefs
        /// Each group's meter ids, as drawn.
        let shown: [[String]]
        /// Each group's lead: what the small sizes show.
        var leads: [String]? = nil
        var check: (([[Meter]]) -> Void)? = nil
    }

    func testShown() {
        let cases: [Case] = [
            Case(name: "nothing set: the first group leads, the others tightest first", prefs: MeterPrefs(),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]],
                 leads: ["claude-week", "openrouter", "chatgpt-week", "gemini"]),
            Case(name: "a meter hidden", prefs: MeterPrefs(hidden: ["claude-week"]),
                 shown: [["claude-5h"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]],
                 leads: ["claude-5h", "openrouter", "chatgpt-week", "gemini"]),
            Case(name: "a whole group hidden: the next leads", prefs: MeterPrefs(hiddenGroups: ["claude"]),
                 shown: [["chatgpt-5h", "chatgpt-week"], ["openrouter"], ["gemini"]]),
            Case(name: "every meter of a group hidden one by one", prefs: MeterPrefs(hidden: ["chatgpt-5h", "chatgpt-week"]),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["gemini"]]),
            Case(name: "everything hidden", prefs: MeterPrefs(hiddenGroups: ["claude", "chatgpt", "gemini", "openrouter"]),
                 shown: []),
            Case(name: "groups in an order", prefs: MeterPrefs(groupOrder: ["gemini", "chatgpt", "claude", "openrouter"]),
                 shown: [["gemini"], ["chatgpt-5h", "chatgpt-week"], ["claude-5h", "claude-week"], ["openrouter"]]),
            Case(name: "groups partly ordered: the rest after, by the rule",
                 prefs: MeterPrefs(groupOrder: ["chatgpt"]),
                 shown: [["chatgpt-5h", "chatgpt-week"], ["claude-5h", "claude-week"], ["openrouter"], ["gemini"]]),
            Case(name: "an order naming a group that is gone", prefs: MeterPrefs(groupOrder: ["mistral", "gemini"]),
                 shown: [["gemini"], ["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"]]),
            Case(name: "meters in an order", prefs: MeterPrefs(order: ["claude": ["claude-week", "claude-5h"]]),
                 shown: [["claude-week", "claude-5h"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]]),
            Case(name: "an order naming one meter: the rest after it, as they were",
                 prefs: MeterPrefs(order: ["chatgpt": ["chatgpt-week", "chatgpt-gone"]]),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-week", "chatgpt-5h"], ["gemini"]]),
            Case(name: "a lead chosen", prefs: MeterPrefs(prefer: ["claude": "claude-5h"]),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]],
                 leads: ["claude-5h", "openrouter", "chatgpt-week", "gemini"]),
            Case(name: "a chosen lead that is hidden: the tightest shown",
                 prefs: MeterPrefs(hidden: ["claude-5h"], prefer: ["claude": "claude-5h"]),
                 shown: [["claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]],
                 leads: ["claude-week", "openrouter", "chatgpt-week", "gemini"]),
            Case(name: "a chosen lead that is gone", prefs: MeterPrefs(prefer: ["chatgpt": "chatgpt-day"]),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]],
                 leads: ["claude-week", "openrouter", "chatgpt-week", "gemini"]),
            Case(name: "names given", prefs: MeterPrefs(groupNames: ["chatgpt": "Codex", "gemini": ""],
                                                        labels: ["claude-week": "This week", "openrouter": "Credits"]),
                 shown: [["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"], ["gemini"]]) { groups in
                XCTAssertEqual(groups[0].map { $0.label ?? "" }, ["claude-5h", "This week"])
                XCTAssertEqual(groups[0].map(\.name), ["Claude", "Claude"])
                XCTAssertEqual(groups[1][0].label, "Credits")
                XCTAssertEqual(groups[2].map(\.name), ["Codex", "Codex"])  // every meter of the group: the header is the first's
                XCTAssertEqual(groups[3][0].name, "gemini")  // an empty name keeps the meter's own
            },
            Case(name: "everything at once",
                 prefs: MeterPrefs(hidden: ["claude-5h"], groupOrder: ["openrouter", "claude"],
                                   order: ["chatgpt": ["chatgpt-week"]], labels: ["openrouter": "Left"],
                                   prefer: ["chatgpt": "chatgpt-5h"]),
                 shown: [["openrouter"], ["claude-week"], ["chatgpt-week", "chatgpt-5h"], ["gemini"]],
                 leads: ["openrouter", "claude-week", "chatgpt-5h", "gemini"]),
        ]
        for c in cases {
            let groups = c.prefs.shown(meters, at: now)
            XCTAssertEqual(groups.map { $0.map(\.id) }, c.shown, c.name)
            if let leads = c.leads {
                XCTAssertEqual(groups.map { c.prefs.lead($0.map { $0.reading(at: now) })?.meter.id ?? "" }, leads, c.name)
            }
            c.check?(groups)
        }
    }

    /// The tab lists hidden ones too, where they would be.
    func testArranged() {
        let prefs = MeterPrefs(hidden: ["claude-week"], hiddenGroups: ["gemini"], groupOrder: ["gemini"])
        XCTAssertEqual(prefs.arranged(meters, at: now).map { $0.map(\.id) },
                       [["gemini"], ["claude-5h", "claude-week"], ["openrouter"], ["chatgpt-5h", "chatgpt-week"]])
        XCTAssertFalse(prefs.isShown(meters[1]))
        XCTAssertFalse(prefs.isShown(meters[4]))
        XCTAssertTrue(prefs.isShown(meters[0]))
        XCTAssertEqual(MeterPrefs().arranged([], at: now).count, 0)
    }

    /// The file beside pages.json: written and read back; none, empty or broken reads as nothing set; fields it does
    /// not have yet read as empty.
    func testFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meterprefs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = MeterPrefs.directory
        MeterPrefs.directory = dir
        defer { MeterPrefs.directory = saved }

        XCTAssertEqual(MeterPrefs.read(), MeterPrefs())
        let prefs = MeterPrefs(hidden: ["a"], hiddenGroups: ["g"], groupOrder: ["g", "h"], order: ["g": ["b", "a"]],
                               groupNames: ["g": "Group"], labels: ["a": "A"], prefer: ["g": "b"])
        try prefs.write()
        XCTAssertEqual(MeterPrefs.read(), prefs)
        XCTAssertTrue(MeterPrefs().isEmpty)
        XCTAssertFalse(prefs.isEmpty)

        let file = dir.appendingPathComponent(MeterPrefs.fileName)
        for (text, expected) in [("", MeterPrefs()), ("not json", MeterPrefs()), ("[]", MeterPrefs()),
                                 (#"{"hidden":["x"]}"#, MeterPrefs(hidden: ["x"])), ("{}", MeterPrefs())] {
            try Data(text.utf8).write(to: file)
            XCTAssertEqual(MeterPrefs.read(), expected, text)
        }
    }
}
