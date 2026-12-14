import Foundation

/// The meter files in ~/.local/state/deskdash/meters/ (docs/meters.md), for the widgets' feed: every `*.json` there,
/// in file-name order. A file is read again only when it changes; one that cannot be read, or holds a meter that
/// cannot be, is skipped and its problems logged once per version of the file. It never throws or crashes on a file.
@MainActor
final class MeterFiles {
    let directory: URL
    private let report: (String) -> Void
    private var cache: [String: (modified: Date, size: Int, result: MeterFile.Result)] = [:]
    private var reported: Set<String> = []

    static var standard: URL { URL(fileURLWithPath: WidgetFeed.home + MeterFile.folder, isDirectory: true) }

    init(directory: URL = MeterFiles.standard, report: @escaping (String) -> Void = { log($0) }) {
        self.directory = directory
        self.report = report
    }

    /// Every file's meters, with each file's problems (for `deskdash meters`).
    func scan() -> [(file: String, result: MeterFile.Result)] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
            .sorted()
        var out: [(String, MeterFile.Result)] = []
        var seen: Set<String> = []
        for name in names {
            let url = directory.appendingPathComponent(name)
            seen.insert(url.path)
            guard let a = try? fm.attributesOfItem(atPath: url.path), a[.type] as? FileAttributeType != .typeDirectory
            else { continue }
            let modified = a[.modificationDate] as? Date ?? Date()
            let size = (a[.size] as? Int) ?? 0
            if let cached = cache[url.path], cached.modified == modified, cached.size == size {
                out.append((name, cached.result))
                continue
            }
            var result: MeterFile.Result
            if size == 0 {
                result = MeterFile.Result()  // being written by a script that does not write atomically: next time
            } else if size > MeterFile.maxBytes {
                result = MeterFile.Result(problems: ["larger than \(MeterFile.maxBytes / 1024) KB: not read"])
            } else if let data = try? Data(contentsOf: url) {
                result = MeterFile.parse(data, name: String(name.dropLast(5)), modified: modified)
            } else {
                result = MeterFile.Result(problems: ["could not be read"])
            }
            cache[url.path] = (modified, size, result)
            out.append((name, result))
        }
        cache = cache.filter { seen.contains($0.key) }
        return out
    }

    /// The meters to show, after `taken` ids (the built-in ones): a later meter with an id already shown is left out.
    func read(after taken: Set<String> = []) -> [Meter] {
        var ids = taken
        var meters: [Meter] = []
        for (file, result) in scan() {
            var problems = result.problems
            for var m in result.meters {
                if ids.insert(m.id).inserted {
                    m.source = file
                    meters.append(m)
                } else {
                    problems.append("id \"\(m.id)\" is already shown: left out")
                }
            }
            let key = file + "\u{1}" + problems.joined(separator: "\u{1}")
            if !problems.isEmpty, reported.insert(key).inserted {
                report("meters/\(file): " + problems.joined(separator: "; "))
            }
        }
        return meters
    }
}

extension AgentLimits {
    /// This agent's windows as meters (Meter.adapt): group `claude` or `chatgpt`.
    func meters(_ config: Config.Limits) -> [Meter] {
        func window(_ w: UsageWindow?) -> WidgetFeed.Limits.Window? {
            w.map { .init(used: $0.used, resetsAt: $0.resetsAt, length: $0.length) }
        }
        let feed = WidgetFeed.Limits(kind: kind.rawValue, plan: plan, session: window(session), week: window(week),
                                     updated: updated)
        let slot = kind == .claude ? config.claudeAccount : config.codexAccount
        guard (1...99).contains(slot) else { return [] }
        return Meter.adapt(feed, models: models).map { raw in
            var meter = raw.forAccount(slot)
            meter.planBelowAlert = config.alertBelow > 0 && 100 - meter.value < config.alertBelow
            return meter
        }
    }
}

enum MetersReport {
    /// `deskdash meters`: what the limits widget would show, one line per meter, and every file's problems.
    @MainActor
    static func report(_ cfg: Config.Limits, directory: URL = MeterFiles.standard) async -> String {
        let now = Date()
        Words.use("en")  // a report for the command line, in English as the rest of it
        let builtIn = await LimitsReader(cfg).read().flatMap { $0.meters(cfg) }
        let files = MeterFiles(directory: directory, report: { _ in })
        let scanned = files.scan()
        let shown = builtIn + files.read(after: Set(builtIn.map(\.id)))
        let prefs = MeterPrefs.read()  // what the app's Meters tab hides: still listed here, marked
        var lines: [String] = []
        for group in Meter.groups(shown) {
            let first = group[0]
            lines.append(first.name + (first.plan.map { " (\($0))" } ?? "") + "  [group \(first.groupKey)]")
            for m in group {
                let r = m.reading(at: now)
                var line = "  \(m.label ?? m.id): \(m.figure(r))"
                if let limit = m.ofLimit { line += " of \(limit)" }
                if m.kind == .window { line += " left" }
                line += "  (\(m.kind.rawValue), \(r.level))"
                if let note = r.note { line += ", " + text(note, now) }
                if !prefs.isShown(m) { line += "  [hidden in deskdash Widgets]" }
                lines.append(line)
            }
        }
        if shown.isEmpty { lines.append("No meters. Claude and Codex: see `deskdash limits`. Others: docs/meters.md.") }
        lines.append("")
        lines.append("Files in \(directory.path):" + (scanned.isEmpty ? " none" : ""))
        for (file, result) in scanned {
            lines.append("  \(file): \(result.meters.count) meter\(result.meters.count == 1 ? "" : "s")"
                + (result.problems.isEmpty ? "" : "; " + result.problems.joined(separator: "; ")))
        }
        return lines.joined(separator: "\n")
    }

    @MainActor static func text(_ note: Meter.Note, _ now: Date) -> String {
        switch note {
        case .rolled: Words.t("Awaiting fresh usage")
        case .runsOut(let d): "runs out in " + Fmt.duration(d.timeIntervalSince(now)) + " at this pace"
        case .resets(let d): "resets in " + Fmt.duration(d.timeIntervalSince(now))
        case .reported(let d): "reported " + Fmt.duration(now.timeIntervalSince(d)) + " ago"
        }
    }
}
