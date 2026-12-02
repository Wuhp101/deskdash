import Foundation

// The desktop widgets' and their app's words (Widget/), looked up by key in strings tables: one folder per language,
// Widget/Words/<language>.lproj, with Localizable.strings (and Localizable.stringsdict where English needs plurals).
// The key is the English text, so code reads as it shows; where one English text needs two translations the key
// starts with a context in brackets ("[macs] TODAY"), which the English table words without it. Adding a language is
// adding a folder (docs/translating.md). Foundation only: compiled into the package (the feeder writes the built-in
// meters' labels), the app and the widget extension.
//
// Each process chooses its language itself and loads that folder's table directly (`Bundle(path:)` of the .lproj),
// whatever language macOS runs the process in: the widget extension follows the feed's `language` (an extension cannot
// follow the app's choice), the app and the feeder `language` in config, else macOS's preferred languages.
// Dates and numbers are not words: they go through the system's formatters with `Words.locale`.

enum Words {
    /// The table in use: an .lproj folder's name ("en", "zh-Hant", "ja"), or, where no tables were found (a bare
    /// `deskdash` binary), the language asked for, so that the feed still says what the widget should show.
    nonisolated(unsafe) private(set) static var language = match(Locale.preferredLanguages, in: available)

    /// Where the <language>.lproj folders are: set it to a checkout's Widget/Words where there is no bundle (the
    /// snapshot tools, tests). Found by itself otherwise (`find`).
    nonisolated(unsafe) static var folder: URL? = find() {
        didSet { cache.removeAll() }
    }

    nonisolated(unsafe) private static var cache: [String: Bundle] = [:]
    private static let lock = NSLock()

    /// $DESKDASH_WORDS; then the bundle's Resources (the app and the widget extension carry the folders there, where
    /// macOS also finds the App Intents' words); Resources/Words (deskdash.app, which keeps them out of its own
    /// localizations); the app's Resources from a helper inside it (deskdash Feeder.app, in Contents/Helpers); and a
    /// checkout's Widget/Words in the working directory.
    static func find() -> URL? {
        var places: [URL] = []
        if let env = ProcessInfo.processInfo.environment["DESKDASH_WORDS"], !env.isEmpty {
            places.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        if let resources = Bundle.main.resourceURL {
            places += [resources, resources.appendingPathComponent("Words")]
        }
        let bundle = Bundle.main.bundleURL
        if bundle.deletingLastPathComponent().lastPathComponent == "Helpers" {
            places.append(bundle.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources"))
        }
        places.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Widget/Words"))
        return places.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("en.lproj/Localizable.strings").path) }
    }

    /// The languages there are tables for, English first.
    static var available: [String] { available(in: folder) }

    static func available(in folder: URL?) -> [String] {
        guard let folder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        let found = names.filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
            .filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent("\($0).lproj/Localizable.strings").path) }
        return found.sorted { ($0 == "en" ? "" : $0) < ($1 == "en" ? "" : $1) }
    }

    /// Chooses the language: `preference` (config's `language`, the feed's) when it is not empty, else macOS's
    /// preferred languages; the closest table to it ("zh-TW" → "zh-Hant"), or English when none is close.
    static func use(_ preference: String) {
        let wanted = preference.isEmpty ? Locale.preferredLanguages : [preference]
        language = match(wanted, in: available)
    }

    /// `Bundle.preferredLocalizations` matches as macOS does ("zh-HK" → "zh-Hant"), and gives English for a language
    /// with no table ("de", "zh-Hans").
    static func match(_ wanted: [String], in tables: [String]) -> String {
        guard !tables.isEmpty else { return wanted.first.map(code) ?? "en" }
        return Bundle.preferredLocalizations(from: tables, forPreferences: wanted).first ?? "en"
    }

    /// A language as tables name it: "zh-TW" → "zh-Hant", "ja-JP" → "ja", "en_GB" → "en".
    static func code(_ identifier: String) -> String {
        let l = Locale.Language(identifier: identifier)
        guard let lang = l.languageCode?.identifier else { return identifier }
        if lang == "zh", let script = l.script?.identifier ?? Locale.Language(identifier: l.maximalIdentifier).script?.identifier {
            return "zh-\(script)"
        }
        return lang
    }

    /// For dates and numbers in the chosen language: the table's "@locale" ("zh-Hant-TW", "en-GB").
    static var locale: Locale { Locale(identifier: meta("@locale") ?? language) }

    /// For a time written into a sentence ("Resets Fri 7:14 AM"): the Mac's own locale when it speaks the words'
    /// language, so the owner's region and 12/24-hour settings hold as before; else the table's.
    static var timeLocale: Locale { code(Locale.current.identifier) == language ? .current : locale }

    /// The language's name in itself, from its table's "@name" ("English", "繁體中文"), for choosing one.
    static func name(of language: String) -> String {
        bundle(language).map { $0.localizedString(forKey: "@name", value: language, table: "Localizable") } ?? language
    }

    /// Whether capitals are spaced out (letter-spaced headers): for alphabets, not for Chinese or Japanese.
    static var spacedCapitals: Bool {
        let l = Locale.Language(identifier: language)
        let script = l.script?.identifier ?? Locale.Language(identifier: l.maximalIdentifier).script?.identifier ?? "Latn"
        return ["Latn", "Cyrl", "Grek"].contains(script)
    }

    // MARK: lookup

    /// The key's text in the chosen language; in English where that table lacks it; the key itself (less its
    /// "[context] ") where no table has it.
    static func t(_ key: String) -> String {
        let missing = "\u{1}"
        for lang in language == "en" ? ["en"] : [language, "en"] {
            if let text = bundle(lang)?.localizedString(forKey: key, value: missing, table: "Localizable"), text != missing {
                return text
            }
        }
        return bare(key)
    }

    /// A sentence with values in it: the key is a format ("%@ free of %@", "%lld days"), its translations may put the
    /// values in another order ("剩 %1$@，共 %2$@"), and a count (%lld) chooses a plural from the .stringsdict. Each
    /// value is passed as the key's own specifier wants it, so a value of the wrong type cannot crash it: a number
    /// for %@ is written as text, as string interpolation would.
    static func t(_ key: String, _ values: Any...) -> String { format(key, values) }

    static func format(_ key: String, _ values: [Any]) -> String {
        let text = t(key)
        // The key's specifiers, then any the translation adds: a translation may use a value the English leaves out
        // ("%1$@ WEEK" with the name in capitals, "%2$@ 本週" with it as written).
        var specs = specifiers(key)
        for (i, c) in specifiers(text).enumerated() where i >= specs.count { specs.append(c) }
        while specs.count < values.count { specs.append("@") }
        let args: [CVarArg] = specs.indices.map { i in
            let value: Any = i < values.count ? values[i] : ""
            switch specs[i] {
            case "d", "i", "u", "x", "X", "o", "c": return (value as? Int) ?? Int("\(value)") ?? 0
            case "f", "e", "g", "E", "G", "a": return (value as? Double) ?? (value as? Int).map(Double.init) ?? Double("\(value)") ?? 0
            default: return "\(value)" as NSString
            }
        }
        return String(format: text, locale: locale, arguments: args)
    }

    /// Each value's conversion in a format, by position: "%2$@ of %1$lld" → ["d", "@"]. "%%" is no value.
    static func specifiers(_ format: String) -> [Character] {
        var out: [Int: Character] = [:]
        var next = 1
        let chars = Array(format)
        var i = 0
        while i < chars.count {
            guard chars[i] == "%" else { i += 1; continue }
            i += 1
            guard i < chars.count, chars[i] != "%" else { i += 1; continue }
            var digits = ""
            var j = i
            while j < chars.count, chars[j].isNumber { digits.append(chars[j]); j += 1 }
            var position = next
            if j < chars.count, chars[j] == "$", let n = Int(digits) { position = n; i = j + 1 } else { next += 1 }
            while i < chars.count, "-+ #0123456789.lhqLzjt'".contains(chars[i]) { i += 1 }
            if i < chars.count { out[position] = chars[i] }
            i += 1
        }
        return (out.keys.max().map { Array(1...$0) } ?? []).map { out[$0] ?? "@" }
    }

    /// "[macs] TODAY" → "TODAY".
    static func bare(_ key: String) -> String {
        guard key.hasPrefix("["), let end = key.firstIndex(of: "]") else { return key }
        return String(key[key.index(after: end)...].drop { $0 == " " })
    }

    private static func meta(_ key: String) -> String? {
        let text = bundle(language)?.localizedString(forKey: key, value: "", table: "Localizable") ?? ""
        return text.isEmpty ? nil : text
    }

    /// The language's folder as a bundle of its own: Foundation then reads its Localizable.strings and .stringsdict
    /// (plural rules included) as it would a bundle's, but in this language rather than the process's.
    private static func bundle(_ language: String) -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        if let b = cache[language] { return b }
        guard let folder, let b = Bundle(path: folder.appendingPathComponent("\(language).lproj").path) else { return nil }
        cache[language] = b
        return b
    }
}
