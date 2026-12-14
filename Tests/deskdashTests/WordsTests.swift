import Foundation
import XCTest

@testable import deskdash

// The widgets' words (Sources/deskdash/Words.swift, tables in Widget/Words): every key the code uses is in every
// table and every table key is used, each translation's values agree with its key's, and the lookup itself (the
// language chosen, the fallbacks, formats in another order, plurals). The check docs/translating.md points to.

final class WordsTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let tables = root.appendingPathComponent("Widget/Words")

    /// The checkout's tables, in `language`: for tests that look at words (the built-in meters' labels).
    static func speak(_ language: String) {
        if Words.folder != tables { Words.folder = tables }
        Words.use(language)
    }

    // MARK: keys in code and in the tables

    /// The words' sources: the widget extension, the app, and the shared files (scripts/widget-sources.sh).
    static func sources() throws -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        for dir in ["Widget/Extension", "Widget/Host", "Updater", "Phone/App", "Phone/Shared", "Phone/Widgets", "Watch"] {
            let url = root.appendingPathComponent(dir)
            files += try fm.contentsOfDirectory(atPath: url.path).filter { $0.hasSuffix(".swift") }.sorted()
                .map { url.appendingPathComponent($0) }
        }
        let list = try String(contentsOf: root.appendingPathComponent("scripts/widget-sources.sh"), encoding: .utf8)
        let shared = list.components(separatedBy: "WIDGET_SHARED=\"").last?.components(separatedBy: "\"").first ?? ""
        files += shared.split(separator: " ").map { root.appendingPathComponent(String($0)) }
        files.append(root.appendingPathComponent("Sources/deskdash/Sound.swift"))
        files.append(root.appendingPathComponent("Sources/deskdash/Tokens.swift"))
        files.append(root.appendingPathComponent("Sources/deskdash/UsageComparison.swift"))
        files.append(root.appendingPathComponent("Sources/deskdash/DeskDash.swift"))
        return files
    }

    /// The keys a source uses: the first argument of `Words.t(` or `t(` when it is a string literal (or literals
    /// joined with +), and the App Intents' literals, which macOS looks up in the same table by itself.
    static func keys(in source: String) -> [String] {
        var keys: [String] = []
        let s = Array(source)
        /// A literal's text from s[i] (a quote) as written, escapes and all; nil if it has an interpolation.
        func literal(_ i: Int) -> (end: Int, text: String)? {
            var j = i + 1, text = ""
            while j < s.count, s[j] != "\"" {
                if s[j] == "\\" {
                    if s[j + 1] == "(" { return nil }
                    text.append(s[j]); text.append(s[j + 1]); j += 2
                    continue
                }
                text.append(s[j]); j += 1
            }
            return (j + 1, text)
        }
        func skipSpace(_ i: Int) -> Int {
            var i = i
            while i < s.count, s[i].isWhitespace { i += 1 }
            return i
        }
        var i = 0
        while i < s.count {
            // t( not preceded by a letter, digit, _ or ".", or Words.t(
            var call = false
            if s[i] == "t", i + 1 < s.count, s[i + 1] == "(" {
                let before = i > 0 ? s[i - 1] : " "
                call = !(before.isLetter || before.isNumber || before == "_") && (before != "." || String(s[max(0, i - 6)..<i]) == "Words.")
            }
            guard call else { i += 1; continue }
            var j = skipSpace(i + 2)
            guard j < s.count, s[j] == "\"", var (end, key) = literal(j) else { i += 1; continue }
            while true {  // "..." + "..."
                j = skipSpace(end)
                guard j < s.count, s[j] == "+" else { break }
                j = skipSpace(j + 1)
                guard j < s.count, s[j] == "\"", let next = literal(j) else { break }
                end = next.end
                key += next.text
            }
            keys.append(key)
            i = end
        }
        let intents = [#"LocalizedStringResource = "([^"\\]*)""#, #"IntentDescription\("([^"\\]*)"\)"#,
                       #"@Parameter\(title: "([^"\\]*)""#, #"TypeDisplayRepresentation = "([^"\\]*)""#]
        for pattern in intents { keys += matches(pattern, in: source) }
        for block in matches(#"caseDisplayRepresentations[^=]*= \[([^\]]*)\]"#, in: source) {
            keys += matches(#"\.\w+: "([^"\\]*)""#, in: block)
        }
        // Board.swift's subtitle, an interpolation macOS turns into this key ("\(size) · \(tiles) tiles").
        if source.contains(#"subtitle: "\(size) · \(tiles) tiles""#) { keys.append("%@ · %lld tiles") }
        return keys
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// A table's keys and texts: Localizable.strings, and the keys of Localizable.stringsdict (the plurals).
    static func table(_ language: String) throws -> (strings: [String: String], plurals: [String: Any]) {
        let dir = tables.appendingPathComponent("\(language).lproj")
        let strings = try PropertyListSerialization.propertyList(from: Data(contentsOf: dir.appendingPathComponent("Localizable.strings")),
                                                                 format: nil) as? [String: String] ?? [:]
        let dict = dir.appendingPathComponent("Localizable.stringsdict")
        let plurals = FileManager.default.fileExists(atPath: dict.path)
            ? try PropertyListSerialization.propertyList(from: Data(contentsOf: dict), format: nil) as? [String: Any] ?? [:] : [:]
        return (strings, plurals)
    }

    /// Swift literal text as the .strings file holds it: the escapes the two share read the same.
    static func unescape(_ key: String) -> String {
        key.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    func testEveryKeyInEveryTableAndNoneUnused() throws {
        var used: [String: String] = [:]  // key → the first file using it
        for file in try Self.sources() {
            for key in Self.keys(in: try String(contentsOf: file, encoding: .utf8)) where used[Self.unescape(key)] == nil {
                used[Self.unescape(key)] = file.lastPathComponent
            }
        }
        XCTAssertGreaterThan(used.count, 300, "the scan found too few keys: has the way code calls Words changed?")
        let meta: Set<String> = ["@locale", "@name"]
        let languages = Words.available(in: Self.tables)
        XCTAssertTrue(languages.contains("en") && languages.contains("zh-Hant"), "\(languages)")
        for language in languages {
            let (strings, plurals) = try Self.table(language)
            let have = Set(strings.keys).union(plurals.keys)
            for key in used.keys.sorted() where !have.contains(key) {
                XCTFail("\(language).lproj has no \"\(key)\" (used in \(used[key]!))")
            }
            for key in have.subtracting(used.keys).subtracting(meta).sorted() {
                XCTFail("\(language).lproj has \"\(key)\", which no code uses")
            }
            for key in meta where strings[key] == nil { XCTFail("\(language).lproj has no \"\(key)\"") }
        }
    }

    /// Each translation's values have the key's types where both have them, and one with values keeps at least one;
    /// a plural's forms likewise.
    func testTranslationsKeepTheValues() throws {
        for language in Words.available(in: Self.tables) {
            let (strings, plurals) = try Self.table(language)
            var texts = strings.map { ($0.key, $0.value) }
            for (key, entry) in plurals {
                for case let (name, rule as [String: Any]) in (entry as? [String: Any]) ?? [:] where name != "NSStringLocalizedFormatKey" {
                    texts += rule.filter { !$0.key.hasPrefix("NSString") }.compactMap { v in (v.value as? String).map { (key, $0) } }
                }
            }
            for (key, text) in texts where !key.hasPrefix("@") {
                let want = Words.specifiers(key), got = Words.specifiers(text)
                if !want.isEmpty { XCTAssertFalse(got.isEmpty, "\(language): \"\(text)\" leaves out every value of \"\(key)\"") }
                for (i, c) in got.enumerated() where i < want.count {
                    XCTAssertEqual(c, want[i], "\(language): value \(i + 1) of \"\(text)\" is %\(c), the key's %\(want[i])")
                }
            }
        }
    }

    // MARK: the lookup

    func testLookup() {
        Self.speak("zh-Hant")
        XCTAssertEqual(Words.language, "zh-Hant")
        XCTAssertEqual(Words.t("Plan limits"), "額度")
        XCTAssertEqual(Words.t("[widget] Plan limits"), "方案額度")
        XCTAssertEqual(Words.t("%@ free of %@", "1 GB", "2 TB"), "剩 1 GB，共 2 TB")
        // Values in another order than the key's.
        XCTAssertEqual(Words.t("Add a tile at column %1$@, row %2$@", 3, 2), "在第 2 列第 3 欄新增格子")
        // A value only the translation uses, and a count passed as a number to a %@.
        XCTAssertEqual(Words.t("%1$@ WEEK", "FABLE", "Fable"), "Fable 本週")
        XCTAssertEqual(Words.t("Step %@ of %@", 2, 5), "第 2 步，共 5 步")
        XCTAssertEqual(Words.t("%lld days", 1), "1 天")
        XCTAssertEqual(Words.locale.identifier, "zh-Hant-TW")
        XCTAssertFalse(Words.spacedCapitals)
        XCTAssertEqual(Words.t("no such key"), "no such key")

        Self.speak("en")
        XCTAssertEqual(Words.t("[macs] TODAY"), "TODAY")  // the context is the key's, not the text's
        XCTAssertEqual(Words.t("[short] Runs out in %@", "2h"), "out in 2h")
        XCTAssertEqual(Words.t("%1$@ WEEK", "FABLE", "Fable"), "FABLE WEEK")
        XCTAssertEqual([1, 4].map { Words.t("%lld days", $0) }, ["1 day", "4 days"])  // plurals from the .stringsdict
        XCTAssertEqual(Words.t("TOKENS · %lld WEEKS", 1), "TOKENS · 1 WEEK")
        XCTAssertEqual(Words.t("Rain %@%%", 20), "Rain 20%")
        XCTAssertEqual(Words.t("[no table has this] Hello"), "Hello")
        XCTAssertTrue(Words.spacedCapitals)

        Self.speak("ja")
        XCTAssertEqual(Words.language, "ja")
        XCTAssertNotEqual(Words.t("Plan limits"), "Plan limits")
        XCTAssertEqual(Words.t("%lld days", 3), "3日")
    }

    func testChoosingTheLanguage() {
        struct Case { let wanted: [String]; let chosen: String }
        let tables = ["en", "ja", "zh-Hant"]
        let cases = [
            Case(wanted: ["zh-Hant-TW"], chosen: "zh-Hant"), Case(wanted: ["zh-TW"], chosen: "zh-Hant"),
            Case(wanted: ["zh-HK"], chosen: "zh-Hant"), Case(wanted: ["zh-Hant"], chosen: "zh-Hant"),
            Case(wanted: ["ja-JP"], chosen: "ja"), Case(wanted: ["en-GB"], chosen: "en"),
            Case(wanted: ["de-DE"], chosen: "en"), Case(wanted: ["zh-Hans-CN"], chosen: "en"),
            Case(wanted: ["fr", "ja"], chosen: "ja"),
        ]
        for c in cases { XCTAssertEqual(Words.match(c.wanted, in: tables), c.chosen, "\(c.wanted)") }
        // No tables (a bare binary): the language asked for, as a table would be named, for the feed to pass on.
        XCTAssertEqual(Words.match(["zh-TW"], in: []), "zh-Hant")
        XCTAssertEqual(Words.match(["ja-JP"], in: []), "ja")
        XCTAssertEqual(Words.code("en_GB"), "en")
    }

    func testSpecifiers() {
        struct Case { let format: String; let specs: String }
        let cases = [
            Case(format: "plain", specs: ""), Case(format: "100%%", specs: ""), Case(format: "%@ of %@", specs: "@@"),
            Case(format: "%2$@ of %1$lld", specs: "d@"), Case(format: "%.1f%%", specs: "f"), Case(format: "%1$@ · %2$#@n@", specs: "@@"),
            Case(format: "%lld 天", specs: "d"),
        ]
        for c in cases { XCTAssertEqual(String(Words.specifiers(c.format)), c.specs, c.format) }
    }

    /// The feed's language: written beside `chinese` for older widget builds, and read from `chinese` in older feeds.
    func testFeedLanguage() throws {
        var feed = WidgetFeed()
        feed.set(language: "zh-Hant")
        XCTAssertTrue(feed.chinese)
        feed.set(language: "ja")
        XCTAssertFalse(feed.chinese)
        let data = try JSONEncoder().encode(feed)
        XCTAssertEqual(try JSONDecoder().decode(WidgetFeed.self, from: data).languageCode, "ja")
        let old = #"{"version":1,"written":0,"chinese":true,"use24h":true,"pages":[],"sessions":[],"markets":[],"limits":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(WidgetFeed.self, from: Data(old.utf8)).languageCode, "zh-Hant")
    }
}
