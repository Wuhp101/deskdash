#if os(macOS)
import Foundation

/// Preserve unedited fields and never replace an unreadable or externally changed file.
struct ConfigFile {
    static let url = URL(fileURLWithPath: WidgetFeed.home + "/.config/deskdash/config.json")
    var root: [String: Any]
    private var file: URL
    private var original: Data?
    private(set) var needsReload = false

    /// Use the same JSON5 parser as the feeder. Stripping comments and trailing
    /// commas with string replacements can alter quoted paths and names.
    private struct Value: Decodable {
        let raw: Any

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { raw = NSNull() }
            else if let b = try? c.decode(Bool.self) { raw = b }
            else if let s = try? c.decode(String.self) { raw = s }
            else if let n = try? c.decode(Int64.self) { raw = n }
            else if let n = try? c.decode(UInt64.self) { raw = n }
            else if let n = try? c.decode(Double.self), n.isFinite { raw = n }
            else if let a = try? c.decode([Value].self) { raw = a.map(\.raw) }
            else { raw = try c.decode([String: Value].self).mapValues(\.raw) }
        }
    }

    private static func contents(_ url: URL) throws -> Data? {
        var info = stat()
        if lstat(url.path, &info) != 0 && errno == ENOENT { return nil }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadInvalidFileName) }
        return try Data(contentsOf: url)
    }

    static func load(from file: URL = url) -> Self {
        do {
            guard let data = try contents(file) else { return Self(root: [:], file: file) }
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            let root = try decoder.decode([String: Value].self, from: data).mapValues(\.raw)
            if let share = root["share"] {
                guard let fields = share as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                for key in ["publish", "sessionNames", "systemMetrics", "activity", "usage", "allowances", "customMeters"] {
                    if let flag = fields[key], !(flag is Bool) { throw CocoaError(.fileReadCorruptFile) }
                }
            }
            return Self(root: root, file: file, original: data)
        } catch {
            return Self(root: [:], file: file, needsReload: true)
        }
    }

    func value(_ section: String, _ key: String) -> Any? { (root[section] as? [String: Any])?[key] }

    mutating func set(_ section: String, _ key: String, _ value: Any?) {
        var part = root[section] as? [String: Any] ?? [:]
        part[key] = value
        root[section] = part.isEmpty ? nil : part
    }

    mutating func clearFolder(automaticAvailable: Bool) {
        if !automaticAvailable { set("share", "publish", false) }
        set("share", "folder", "")
    }

    mutating func save() {
        guard !needsReload else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard try Self.contents(file) == original else { needsReload = true; return }
            try data.write(to: file, options: original == nil ? .withoutOverwriting : .atomic)
            original = data
        } catch { needsReload = true }
    }
}
#endif
