import Foundation

/// Tokens one agent used, by kind. Cache reads are the conversation so far, read again on every turn: most of the
/// total, and the cheapest kind.
struct TokenCount: Codable, Equatable, Sendable {
    var input = 0  // new input, including what was written to the prompt cache
    var cached = 0  // input read back from the prompt cache
    var output = 0  // what the model wrote, reasoning included

    var total: Int { input + cached + output }

    // A delta may reclassify cached input. Only its resulting counters must
    // be nonnegative. Do not partially apply a delta that exceeds Int.
    fileprivate mutating func accumulate(_ delta: TokenCount) -> Bool {
        let (i, oi) = input.addingReportingOverflow(delta.input)
        let (c, oc) = cached.addingReportingOverflow(delta.cached)
        let (o, oo) = output.addingReportingOverflow(delta.output)
        guard !oi, !oc, !oo, i >= 0, c >= 0, o >= 0,
              c <= Int.max - i, o <= Int.max - i - c else { return false }
        self = TokenCount(input: i, cached: c, output: o)
        return true
    }

    static func + (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(input: a.input + b.input, cached: a.cached + b.cached, output: a.output + b.output)
    }

    static func - (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(input: a.input - b.input, cached: a.cached - b.cached, output: a.output - b.output)
    }

    static func += (a: inout TokenCount, b: TokenCount) { a = a + b }
    static func -= (a: inout TokenCount, b: TokenCount) { a = a - b }
}

/// One day's tokens, per agent. In the history file it is an object of agents, {"claude": {...}, "codex": {...}}, and
/// an agent this version does not know is kept as it is.
struct DayTokens: Codable, Equatable, Sendable {
    var agents: [String: TokenCount]

    init(agents: [String: TokenCount] = [:]) {
        self.agents = agents
    }

    subscript(_ agent: TokenAgent) -> TokenCount {
        get { agents[agent.rawValue] ?? TokenCount() }
        set { agents[agent.rawValue] = newValue }
    }

    var total: Int { agents.values.reduce(0) { $0 + $1.total } }
    var all: TokenCount { agents.values.reduce(TokenCount(), +) }

    static func + (a: DayTokens, b: DayTokens) -> DayTokens {
        DayTokens(agents: a.agents.merging(b.agents, uniquingKeysWith: +))
    }

    /// The larger count of each agent. Logs only ever grow until they are deleted, so the larger one is the more
    /// complete.
    static func fuller(_ a: DayTokens, _ b: DayTokens) -> DayTokens {
        var merged = a.agents.merging(b.agents) { $0.total >= $1.total ? $0 : $1 }
        // A corrected cache split changes neither gross input nor output. Prefer the
        // current rollout in that tie, including after restarting with old history.
        if let old = a.agents["codex"], let live = b.agents["codex"],
           old.total == live.total, old.output == live.output { merged["codex"] = live }
        return DayTokens(agents: merged)
    }

    init(from decoder: Decoder) throws {
        agents = try decoder.singleValueContainer().decode([String: TokenCount].self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(agents)
    }
}

// The history file outlives versions of deskdash: a field it does not have yet reads as zero.
extension TokenCount {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.get(.input, 0)
        cached = try c.get(.cached, 0)
        output = try c.get(.output, 0)
    }
}

/// Every day's tokens deskdash knows of, by `LocalDay` number.
struct TokenHistory: Equatable, Sendable {
    var days: [Int: DayTokens] = [:]
    var scanned: Date?
    var observedToday: DayTokens?
    var unreadLogs = 0
    var unreadFolders = 0

    var scanWarning: String? {
        if unreadFolders > 0 {
            return Words.t("Incomplete scan. Unread folders: %d. Unread logs: %d.", unreadFolders, unreadLogs)
        }
        guard unreadLogs > 0 else { return nil }
        return Words.t("Incomplete scan. Unread logs: %d. Totals may be partial.", unreadLogs)
    }

    /// A retained maximum may outlive a removed source or a corrected rollout. Keep historical
    /// totals locally, but never advertise a conflicting count as a current measurement.
    func verified(at now: Date) -> Bool {
        guard let scanned else { return true }  // previews
        guard WidgetFeed.validScan(scanned, written: now, at: now), let observedToday else { return false }
        return observedToday.agents.filter { $0.value.total > 0 }
            == on(LocalDay.of(now)).agents.filter { $0.value.total > 0 }
    }

    func report(at now: Date) -> RemoteStatus.Tokens? {
        guard verified(at: now) else { return nil }
        let today = LocalDay.of(now)
        let day = on(today)
        let week = sum(today - 6...today)
        guard week.total > 0 else { return nil }
        var result = RemoteStatus.Tokens(today: day.total, week: week.total,
                                        byAgent: day.agents.mapValues(\.total).filter { $0.value > 0 },
                                        weekByAgent: week.agents.mapValues(\.total).filter { $0.value > 0 })
        result.scanned = scanned
        result.stamp(at: now)
        return result
    }

    func on(_ day: Int) -> DayTokens { days[day] ?? DayTokens() }

    func sum(_ range: ClosedRange<Int>) -> DayTokens {
        range.reduce(DayTokens()) { $0 + on($1) }
    }

    /// Every day on record: what the logs on this Mac hold, and the history file's days.
    var allTime: Int { days.values.reduce(0) { $0 + $1.total } }

    func used(in range: ClosedRange<Int>) -> Bool {
        days.contains { range.contains($0.key) && $0.value.total > 0 }
    }

    /// Days in a row with any use, up to today. A day without use yet does not end the streak until it is over.
    func streak(through today: Int) -> Int {
        var day = on(today).total > 0 ? today : today - 1
        var count = 0
        while on(day).total > 0 {
            count += 1
            day -= 1
        }
        return count
    }

    /// For `snapshot --demo`: a made-up year of use that grows toward today, heavy on weekdays, light or none at
    /// weekends, with Codex on about half the days and Gemini on a quarter, both today. The same day always gets the
    /// same numbers.
    static func demo(today: Int) -> TokenHistory {
        var days: [Int: DayTokens] = [:]
        for day in (today - 7 * 54)...today {
            var seed = UInt64(bitPattern: Int64(day)) &* 0x9E37_79B9_7F4A_7C15
            func random() -> Double {  // splitmix64, 0..<1
                seed &+= 0x9E37_79B9_7F4A_7C15
                var z = seed
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
            }
            let weekend = [0, 6].contains(LocalDay.weekday(day))
            guard day == today || random() >= (weekend ? 0.55 : 0.1) else { continue }
            let trend = 0.35 + 0.65 * Double(day - today + 7 * 54) / Double(7 * 54)
            let claude = 95e6 * trend * (weekend ? 0.3 : 1) * (0.2 + 1.6 * random())
            let codex = day == today || random() < 0.5 ? claude * 0.35 * random() : 0
            let gemini = day == today || random() < 0.25 ? claude * 0.2 * random() : 0
            func split(_ total: Double) -> TokenCount {
                TokenCount(input: Int(total * 0.035), cached: Int(total * 0.95), output: Int(total * 0.015))
            }
            var tokens = DayTokens()
            for (agent, total) in [(TokenAgent.claude, claude), (.codex, codex), (.gemini, gemini)] where total > 0 {
                tokens[agent] = split(total)
            }
            days[day] = tokens
        }
        return TokenHistory(days: days)
    }
}

/// A calendar day in this Mac's time zone, as a count of days since 1 January 1970. Plain arithmetic, so a day's
/// weekday and month need no Calendar, and a day's key in the history file reads as its date.
enum LocalDay {
    static func of(_ date: Date, zone: TimeZone = .current) -> Int {
        floorDiv(Int(date.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: date), 86_400)
    }

    /// 0 is Sunday, 6 Saturday: Calendar's weekday minus one. 1 January 1970 was a Thursday.
    static func weekday(_ day: Int) -> Int { ((day + 4) % 7 + 7) % 7 }

    /// Year, month (1-12) and day of the month (Howard Hinnant's civil_from_days).
    static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719_468
        let era = floorDiv(z, 146_097)
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
    }

    /// The inverse of `civil` (days_from_civil).
    static func number(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = floorDiv(y, 400)
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    /// "2026-09-23", the history file's key for a day.
    static func key(_ day: Int) -> String {
        let c = civil(day)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    static func day(key: String) -> Int? {
        guard key.utf8.count == 10 else { return nil }
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = validDay(year, month, day), Self.key(date) == key else { return nil }
        return date
    }

    private static func validDay(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let date = number(year: year, month: month, day: day)
        return civil(date) == (year, month, day) ? date : nil
    }

    /// Seconds since 1970 from an ISO 8601 timestamp as both agents write them, "2026-09-23T07:34:57.718Z"; an offset
    /// such as "+08:00" in place of the Z is understood too.
    static func seconds(iso text: String) -> Int? {
        var text = text
        return text.withUTF8 { b -> Int? in
            func digits(_ at: Int, _ count: Int) -> Int? {
                guard at + count <= b.count else { return nil }
                var v = 0
                for i in at..<at + count {
                    let d = Int(b[i]) &- 48
                    guard (0...9).contains(d) else { return nil }
                    v = v * 10 + d
                }
                return v
            }
            guard b.count >= 20, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
                  b[10] == UInt8(ascii: "T"), b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":"),
                  let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
                  let date = validDay(year, month, day),
                  let hour = digits(11, 2), hour < 24, let minute = digits(14, 2), minute < 60,
                  let second = digits(17, 2), second < 60 else { return nil }
            var i = 19
            if b[i] == UInt8(ascii: ".") {
                i += 1
                guard digits(i, 1) != nil else { return nil }
                while i < b.count, (48...57).contains(b[i]) { i += 1 }
            }
            guard i < b.count else { return nil }
            let local = date * 86_400 + hour * 3600 + minute * 60 + second
            if b[i] == UInt8(ascii: "Z") { return i + 1 == b.count ? local : nil }
            let length = b.count - i
            guard b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-"),
                  length == 5 || (length == 6 && b[i + 3] == UInt8(ascii: ":")),
                  let h = digits(i + 1, 2), h < 24, let m = digits(b.count - 2, 2), m < 60 else { return nil }
            return local - (b[i] == UInt8(ascii: "+") ? 1 : -1) * (h * 3600 + m * 60)
        }
    }

    static func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
}

/// Reads token counts out of the agents' own logs on this Mac:
///  - Claude Code's transcripts, `<projects>/<project>/<session>.jsonl`, and its subagents' beside them in
///    `<session>/subagents/`, a workflow's agents one level further down (`workflows/wf_<id>/`). Each assistant line
///    carries the API's `usage`. A reply with several blocks is written as several lines, each with the reply's usage
///    so far (older versions wrote it growing), and a resumed or forked session copies earlier lines into its new file,
///    so a reply counts once, by its message and request ids, at the largest of its lines. `<synthetic>` replies, which
///    Claude Code writes itself, are left out, and so are the `journal.jsonl` files of workflows.
///  - Codex's rollouts, `<codex>/sessions/YYYY/MM/DD/rollout-*.jsonl` and `<codex>/archived_sessions/`. Each response
///    writes a `token_usage_record` with its id. Versions before those records wrote only `token_count` events,
///    whose session totals are counted by the difference from the one before.
///  - Gemini CLI's sessions, `<gemini>/tmp/<project>/chats/*.json`: one JSON file per session, written over as the
///    session grows, so it is read whole when it changes and replaces what it counted before. Each reply in it carries
///    its `tokens`.
///  - Muse Code's sessions, `<muse>/sessions/YYYY/MM/DD/<session>/session.jsonl`, each subagent's in its own
///    `subagent/<id>/session.jsonl` below. Each `model_completed` event carries one model call's usage.
/// Only what carries token counts is decoded, and only the counts and times are kept: never the conversation. It keeps
/// its place in each log, so after the first pass a scan reads only what was appended since the last.
///
/// Claude Code deletes transcripts after 30 days (its `cleanupPeriodDays`), and the page counts all time, so each day's
/// totals are also kept in the history file, `tokens.history`.
actor TokenScanner {
    private typealias Agent = TokenAgent

    /// Sessions rewritten atomically can change twice within one second without changing size.
    private struct FileVersion: Equatable {
        var seconds = 0
        var nanos = 0
        var inode: UInt64 = 0

        init() {}
        init(_ info: stat) {
            seconds = Int(info.st_mtimespec.tv_sec)
            nanos = Int(info.st_mtimespec.tv_nsec)
            inode = UInt64(info.st_ino)
        }
    }

    private struct Transcript {
        let path: String
        let key: String  // Codex's rollouts move to archived_sessions/: they keep their place by file name
        let agent: Agent
        let size: Int
        let modified: FileVersion
    }

    /// A Claude reply's usage: the largest of its lines so far.
    private struct Reply {
        var time: Int  // earliest observed timestamp, independent of file order
        var creditedDay: Int  // keep the actual bucket even if the Mac changes time zone
        var input: Int, cacheWrite: Int, cacheRead: Int, output: Int
    }

    private struct Place {
        var path: String
        var agent: Agent
        var modified: FileVersion
        var offset = 0  // bytes read, up to the end of the last whole line; a Gemini session's size when last read
        var compressedSize: Int?  // offset always refers to uncompressed bytes
        var codexTotal = TokenCount()
        var codexDay: Int?
        var codexDayStart = TokenCount()  // cumulative baseline before this day's first event
        var provisional: [Int: TokenCount] = [:]  // cumulative fallback already counted in earlier chunks
        var codexTime = Int.min
        var codexRecords = false  // this rollout has token_usage_records, which count instead
    }

    private let claude: String?
    private let codexHomes: [String]  // ~/.codex and its siblings (CodexHomes)
    private let gemini: String?
    private let muse: String?
    private var file: URL?  // the history file; nil once it turns out to be one not to write over
    private var needsBackup = false
    private var places: [String: Place] = [:]
    // Keep today's contributing cursors through temporary disconnections. A failed pass
    // must not renew the recorded totals as a fresh measurement.
    private var contributions: [Int: Set<String>] = [:]
    // A newly discovered file can fail before it has a cursor. Retry it even when
    // the parent directory is unchanged and the writer updates the file in place.
    private var retry: [String: Transcript] = [:]
    // A fast pass skips old day directories. Keep listing failures until a full
    // walk can enumerate the recovered subtree, even if no log had a cursor.
    private var unreadFolders = Set<String>()
    // Only a change in accessibility should trigger an early full walk. A recurring
    // readdir error on an otherwise readable mount waits for the five-minute pass.
    private var inaccessible = Set<String>()
    private var walkedAt: Int?  // the last thorough pass
    private var listed: [String: (stamp: Int, folders: [String])] = [:]  // each folder when last listed: its time, in ns
    private var archiveInsertions: [Int]?  // rollback only the new IDs if decompression fails
    private var seen = Set<Int>()  // counted already: Claude replies, Codex responses and Muse calls, by id, hashed
    private var recent: [Int: Reply] = [:]  // Claude replies that can still change the reported week
    private struct GeminiReading: Equatable {
        let day: Int
        let tokens: TokenCount
    }
    // Keep only hashed session/message identities and measurements, never prompts.
    private var sessions: [String: [Int: GeminiReading]] = [:]
    private var geminiDirty = false
    private var geminiConflicts = Set<String>()
    private var lastGeminiConflictDay = Int.min
    private var geminiTotal: [Int: TokenCount] = [:]
    private var arithmeticFailure = false
    private var counted: [Int: DayTokens] = [:]  // what the logs on disk hold, by day
    private var history: [Int: DayTokens]?  // the history file, and what has been added to it since
    private var claudeFloor: [Int: TokenCount] = [:]
    private var codexFloor: [Int: TokenCount] = [:]  // on-disk counts may include deleted logs
    private var saved: [Int: DayTokens]?
    private var savedAt: Date?
    private var zoneBlock = Int.min  // the quarter-hour whose UTC offset is `zoneOffset`
    private var zoneOffset = 0
    private let decoder = JSONDecoder()

    private let comparisonZone: TimeZone?
    // A skipped JSONL row is still missing on the next incremental read. Keep
    // the affected log through the seven-day window sent to other devices.
    private var damaged: [String: (lastDay: Int, file: Transcript)] = [:]
    private var pendingRepair = Set<String>()
    private var invalidDay: Int?
    private var fileDay = 0
    private var comparisonClaudeRequests: [Int: Int] = [:]
    private var comparisonEvents: [Int: (day: Int, tokens: TokenCount)] = [:]

    // Only final response IDs and sequence numbers are immutable. Claude
    // fragments can legitimately grow or move to an earlier day.
    private func checkComparisonEvent(_ key: Int, _ tokens: TokenCount, at time: Int) {
        guard comparisonZone != nil else { return }
        let date = day(of: time)
        if let previous = comparisonEvents[key] {
            if previous.day != date || previous.tokens != tokens { rejectUsageRow() }
        } else {
            comparisonEvents[key] = (date, tokens)
        }
    }

    private func rejectUsageRow(at time: Int? = nil) {
        let date = time.map { day(of: $0) } ?? fileDay
        invalidDay = max(date, invalidDay ?? date)
    }

    // A repair can change IDs, anonymous records and cumulative baselines.
    // Rebuild the live index together so replay cannot add to the old counts.
    // Keep retained history and today's required files across the rebuild.
    private func needsReplay(_ file: Transcript) -> Bool {
        guard file.size > 0, let previous = damaged[file.key]?.file,
              previous.modified != file.modified else { return false }
        return previous.modified.inode != file.modified.inode || file.size <= previous.size ||
            file.path.hasSuffix(".zst")
    }

    init(_ cfg: Config.Tokens, comparisonZone: TimeZone? = nil) {
        self.comparisonZone = comparisonZone
        func folder(_ path: String) -> String? { path.isEmpty ? nil : Paths.resolve(path).path }
        claude = folder(cfg.claude)
        codexHomes = folder(cfg.codex).map { comparisonZone == nil ? CodexHomes.of($0) : [$0] } ?? []
        gemini = folder(cfg.gemini)
        muse = folder(cfg.muse)
        file = cfg.history.isEmpty ? nil : Paths.resolve(cfg.history)
    }

    /// Reads what the logs gained since the last call and returns every day known, from the logs and the history file.
    /// `save` writes the history file when it has changed, at most every 10 minutes (and when a day ends): the logs
    /// keep the latest days anyway.
    func refresh(now: Date = Date(), save: Bool) -> TokenHistory {
        let first = history == nil
        if first {
            if let path = file {
                let loaded = Self.load(path)
                history = loaded.days
                needsBackup = loaded.damaged
            } else {
                history = [:]
            }
            claudeFloor = history?.mapValues { $0[.claude] } ?? [:]
            codexFloor = history?.mapValues { $0[.codex] } ?? [:]
            saved = history
        }
        let started = Date()
        let clock = Int(now.timeIntervalSince1970)
        let today = LocalDay.of(now, zone: comparisonZone ?? .current)
        var thorough = (walkedAt.map { clock < $0 || clock - $0 >= 300 } ?? true)
            || inaccessible.contains { path in
                var info = stat()
                return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && access(path, R_OK | X_OK) == 0
            }
        var (transcripts, present) = find(now: clock, thorough: thorough, today: today)
        let previousHistory = history
        // Do not reread every transcript on each visible-page tick for unchanged
        // corrupt input. A changed hot file or the next full walk retries the scan.
        if arithmeticFailure && !thorough && transcripts.allSatisfy({ file in
            guard let prior = places[file.key] else { return false }
            return prior.modified == file.modified && prior.path == file.path &&
                (prior.compressedSize ?? prior.offset) == file.size
        }) {
            return TokenHistory(days: previousHistory ?? [:], scanned: now, unreadLogs: 1,
                                unreadFolders: unreadFolders.count)
        }
        if arithmeticFailure || transcripts.contains(where: needsReplay) {
            arithmeticFailure = false
            places.removeAll()
            sessions.removeAll()
            geminiTotal.removeAll()
            geminiConflicts.removeAll()
            lastGeminiConflictDay = Int.min
            recent.removeAll()
            counted.removeAll()
            seen.removeAll()
            comparisonEvents.removeAll()
            comparisonClaudeRequests.removeAll()
            if !thorough {
                thorough = true
                (transcripts, present) = find(now: clock, thorough: true, today: today)
            }
        }
        var bytes = 0
        var failed = Set<String>()
        // Each file's reads in a pool of its own: FileHandle's chunks are autoreleased, and a first pass over every
        // log otherwise held them all until it ended (12.7 GB at its peak for 12.7 GB of logs).
        for transcript in transcripts {
            // A failed archive may be large. Retry immediately if it changes, otherwise
            // wait for the next thorough pass without declaring the scan complete.
            if !thorough, transcript.path.hasSuffix(".zst"), let old = retry[transcript.key],
               old.path == transcript.path, old.modified == transcript.modified, old.size == transcript.size { continue }
            // Truncation while a writer replaces a file isn't proof of repair.
            if damaged[transcript.key] != nil && transcript.size == 0 {
                failed.insert(transcript.key)
                continue
            }
            let before = counted[today]?[transcript.agent]
            invalidDay = nil
            fileDay = day(of: transcript.modified.seconds)
            if damaged[transcript.key] != nil && places[transcript.key] == nil {
                pendingRepair.insert(transcript.key)
            }
            let result = autoreleasepool { read(transcript) }
            if let date = invalidDay {
                let previous = pendingRepair.remove(transcript.key) == nil ? damaged[transcript.key]?.lastDay : nil
                damaged[transcript.key] = (max(previous ?? date, date), transcript)
            } else if result >= 0 && pendingRepair.remove(transcript.key) != nil {
                damaged[transcript.key] = nil
            } else {
                damaged[transcript.key]?.file = transcript
            }
            if before != counted[today]?[transcript.agent] {
                contributions[today, default: []].insert(transcript.key)
            }
            if result < 0 {
                failed.insert(transcript.key)
                if (transcript.size > 0 || transcript.agent == .gemini) && transcript.modified.seconds >= clock - 86_400 {
                    retry[transcript.key] = transcript
                } else {
                    retry[transcript.key] = nil
                }
            } else {
                retry[transcript.key] = nil
                bytes += result
            }
        }
        if thorough && unreadFolders.isEmpty {
            // A renamed or removed copy must no longer vote against a repaired session.
            for key in sessions.keys where !present.contains(key) {
                sessions[key] = nil
                geminiDirty = true
            }
        }
        if geminiDirty {
            reconcileGemini(today: today)
            geminiDirty = false
        }
        retry = retry.filter { $0.value.modified.seconds >= clock - 86_400 }
        let required = contributions[today] ?? []
        for key in required {
            guard present.contains(key), let path = places[key]?.path, access(path, R_OK) == 0 else {
                failed.insert(key)
                continue
            }
        }
        let affected = damaged.values.contains { $0.lastDay >= today - 6 }
        let complete = unreadFolders.isEmpty && retry.isEmpty && !affected
            && lastGeminiConflictDay < today - 6 && failed.isDisjoint(with: required)
        failed.formUnion(geminiConflicts)
        failed.formUnion(damaged.keys)
        if thorough {
            walkedAt = clock
            contributions = contributions.filter { (today - 6...today + 1).contains($0.key) }
            // Cumulative rollouts lack response IDs. Losing their cursor causes double counting
            // if an archive vanishes for a pass and then returns.
            places = places.filter { present.contains($0.key) || required.contains($0.key)
                || !$0.value.provisional.isEmpty }
            // A resumed session can deliver an earlier fragment or final output days later.
            // Keep the actual calendar buckets used by the weekly report, including DST.
            recent = recent.filter { $0.value.creditedDay >= today - 6 }
        }

        var merged = history ?? [:]
        for (day, tokens) in counted { merged[day] = merged[day].map { DayTokens.fuller($0, tokens) } ?? tokens }
        // Same-day source totals can fit individually while the combined
        // history exceeds Int. No display, upload or save of partial sums.
        if arithmeticFailure || !Self.fits(merged) {
            arithmeticFailure = true
            history = previousHistory
            return TokenHistory(days: previousHistory ?? [:], scanned: now,
                                unreadLogs: max(1, failed.count), unreadFolders: unreadFolders.count)
        }
        history = merged
        if first {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            log("tokens: read \(transcripts.count == 1 ? "1 log" : "\(transcripts.count) logs"), \(bytes / 1_000_000) MB, "
                + "in \(ms) ms; \(merged.count == 1 ? "1 day" : "\(merged.count) days") on record")
            // The first pass reads every log; what it held is freed, but stays the process's until handed back.
            malloc_zone_pressure_relief(nil, 0)
        }
        let report = TokenHistory(days: merged, scanned: now,
                                  observedToday: complete ? (counted[today] ?? DayTokens()) : nil,
                                  unreadLogs: failed.union(retry.keys).count, unreadFolders: unreadFolders.count)
        if save, let file, merged != saved,
           savedAt.map({ now.timeIntervalSince($0) >= 600 || LocalDay.of($0) != LocalDay.of(now) }) ?? true {
            if needsBackup {
                guard Self.backup(file) else { return report }
                needsBackup = false
            }
            if Self.store(merged, to: file) {
                saved = merged
                savedAt = now
            }
        }
        return report
    }

    /// Compare the same local day before merging in historical maxima. Never rewrite history,
    /// emit paths or transcript content, or equate absent evidence with measured zero.
    static func audit(_ config: Config.Tokens, day: Int) async -> String {
        var logsOnly = config
        logsOnly.history = ""
        let scan = await TokenScanner(logsOnly).refresh(save: false)
        let observed = scan.on(day)
        var retained = DayTokens()
        var lines = ["Local day \(LocalDay.key(day)) (\(TimeZone.current.identifier))",
                     "source  evidence  new-input  cache-read  output  total"]
        if let warning = scan.scanWarning { lines.append(warning) }
        if !config.history.isEmpty {
            let saved = load(Paths.resolve(config.history))
            if saved.damaged { lines.append("History incomplete. Check the original file.") }
            if let counts = saved.days[day] { retained = counts }
        }
        let displayed = DayTokens.fuller(retained, observed)
        for agent in TokenAgent.allCases {
            let key = agent.rawValue
            let a = observed.agents[key]
            let b = retained.agents[key]
            guard a != nil || b != nil else { continue }
            for (label, count) in [("logs", a), ("history", b), ("merged", displayed.agents[key])] {
                if let count {
                    lines.append("\(key)  \(label)  \(count.input)  \(count.cached)  \(count.output)  \(count.total)")
                } else {
                    lines.append("\(key)  \(label)  unavailable")
                }
            }
            if let a, let b, a != b {
                lines.append("\(key)  logs-minus-history  \(a.input - b.input)  \(a.cached - b.cached)  "
                             + "\(a.output - b.output)  \(a.total - b.total)")
            }
        }
        if observed.agents.isEmpty { lines.append("No usage evidence in readable logs.") }
        lines.append("Local records only. Compare the same accounts and time window before interpreting differences.")
        return lines.joined(separator: "\n")
    }

    // MARK: finding the logs

    /// The logs to read, and every log seen. A thorough pass, every 5 minutes, lists every folder and looks at every
    /// file. In between, a quick pass looks only where something is likely to have changed: in the folders that gained a
    /// file (a new session), and at the logs written in the last day, with their sessions' subagent folders. A session
    /// resumed after longer waits for the next thorough pass.
    private func find(now: Int, thorough: Bool, today: Int) -> ([Transcript], Set<String>) {
        let recent = now - 86_400
        var out: [Transcript] = []
        var keys = Set<String>()
        if thorough {
            listed = [:]
            unreadFolders.removeAll()
            inaccessible.removeAll()
        }
        func add(_ path: String, _ key: String, _ agent: Agent, _ entry: Entry? = nil) {
            guard !keys.contains(key), let file = entry ?? Self.entry(at: path) else { return }
            keys.insert(key)
            out.append(Transcript(path: path, key: key, agent: agent, size: file.size, modified: file.modified))
        }
        /// The logs in a folder that changed, every one on a thorough pass and the new ones on a quick pass, and
        /// its subfolders.
        func scan(_ dir: String, _ agent: Agent, where wanted: (String) -> Bool) -> [String] {
            let (files, folders) = list(dir, always: thorough)
            for entry in files ?? [] where wanted(entry.name) {
                let path = dir + "/" + entry.name
                let name = entry.name.hasSuffix(".zst") ? String(entry.name.dropLast(4)) : entry.name
                let key = agent == .codex ? name : path
                if thorough || places[key] == nil || (agent == .codex && places[key]?.path != path) {
                    add(path, key, agent, entry)
                }
            }
            return folders
        }
        /// A folder and those below it, `depth` levels down: a quick pass lists only the folders that changed, but
        /// looks into each of them.
        func walk(_ dir: String, _ agent: Agent, depth: Int, where wanted: (String) -> Bool) {
            for folder in scan(dir, agent, where: wanted) where depth > 0 {
                walk(dir + "/" + folder, agent, depth: depth - 1, where: wanted)
            }
        }
        /// On a quick pass: the logs written in the last day. Returns their keys.
        func hot(_ agent: Agent) -> [String] {
            var found: [String] = []
            for (key, place) in places where place.agent == agent && (place.modified.seconds >= recent || contributions[today]?.contains(key) == true) {
                add(place.path, key, agent)
                found.append(key)
            }
            return found
        }
        // The day folders (YYYY/MM/DD) where a new Codex or Muse session starts: yesterday's to tomorrow's, whichever
        // zone the agent dates them in.
        let days = (today - 1...today + 1).map { day in
            let date = LocalDay.civil(day)
            return String(format: "%04d/%02d/%02d", date.year, date.month, date.day)
        }
        if let claude {
            let jsonl = { (name: String) in name.hasSuffix(".jsonl") && name != "journal.jsonl" }  // a journal holds no counts
            for project in list(claude, always: thorough).folders {
                let dir = claude + "/" + project
                for session in scan(dir, .claude, where: jsonl) where thorough {
                    walk(dir + "/" + session + "/subagents", .claude, depth: 3, where: jsonl)
                }
            }
            if !thorough {
                for key in hot(.claude) where !key.contains("/subagents/") {
                    walk(String(key.dropLast(6)) + "/subagents", .claude, depth: 3, where: jsonl)  // a live session's
                }
            }
        }
        for codex in codexHomes {
            // Codex compresses finished rollouts to .jsonl.zst; those are read through zstd, where there is one.
            let rollout = { (name: String) in
                name.hasPrefix("rollout-") && (name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"))
            }
            if thorough {
                walk(codex + "/sessions", .codex, depth: 3, where: rollout)
                walk(codex + "/archived_sessions", .codex, depth: 0, where: rollout)
            } else {
                for day in days { walk(codex + "/sessions/" + day, .codex, depth: 0, where: rollout) }
                walk(codex + "/archived_sessions", .codex, depth: 0, where: rollout)
                _ = hot(.codex)
            }
        }
        if let gemini {
            for project in list(gemini + "/tmp", always: thorough).folders {
                _ = scan(gemini + "/tmp/" + project + "/chats", .gemini, where: { $0.hasSuffix(".json") })
            }
            if !thorough { _ = hot(.gemini) }
        }
        if let muse {
            let session = { (name: String) in name == "session.jsonl" }
            if thorough {
                walk(muse + "/sessions", .muse, depth: 8, where: session)
            } else {
                for day in days { walk(muse + "/sessions/" + day, .muse, depth: 5, where: session) }
                for key in hot(.muse) {
                    walk(String(key.dropLast("session.jsonl".count)) + "subagent", .muse, depth: 4, where: session)
                }
            }
        }
        for (_, file) in damaged.values where !keys.contains(file.key) {
            add(file.path, file.key, file.agent)
        }
        for file in retry.values where !keys.contains(file.key) {
            add(file.path, file.key, file.agent)
        }
        return (out, keys)
    }

    /// A folder's files if it has changed since it was last listed (a file added, removed or renamed), or `always`, and
    /// its subfolders either way: from the last listing when it has not changed.
    private func list(_ path: String, always: Bool) -> (files: [Entry]?, folders: [String]) {
        var info = stat()
        guard stat(path, &info) == 0 else {
            // Optional sources, day folders and subagent directories often do not exist.
            if errno != ENOENT {
                unreadFolders.insert(path)
                inaccessible.insert(path)
            }
            listed[path] = nil
            return (always ? [] : nil, [])
        }
        guard info.st_mode & S_IFMT == S_IFDIR, access(path, R_OK | X_OK) == 0 else {
            unreadFolders.insert(path)
            inaccessible.insert(path)
            listed[path] = nil
            return (nil, [])
        }
        let stamp = Int(info.st_mtimespec.tv_sec) &* 1_000_000_000 &+ info.st_mtimespec.tv_nsec
        if !always, let known = listed[path], known.stamp == stamp { return (nil, known.folders) }
        guard let entries = Self.entries(path) else {
            unreadFolders.insert(path)
            listed[path] = nil
            return (nil, [])
        }
        let folders = entries.filter(\.isDirectory).map(\.name)
        listed[path] = (stamp, folders)
        return (entries.filter { !$0.isDirectory }, folders)
    }

    private struct Entry {
        let name: String
        let isDirectory: Bool
        var size = 0
        var modified = FileVersion()
    }

    /// A folder's subfolders and files, with each file's size and modification time: readdir and fstatat, a fraction of
    /// the cost of FileManager's listing, which makes a URL and its resource values for every entry.
    private static func entries(_ path: String) -> [Entry]? {
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        var out: [Entry] = []
        while true {
            errno = 0
            guard let item = readdir(dir) else { return errno == 0 ? out : nil }
            let name = withUnsafeBytes(of: item.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(item.pointee.d_namlen)), as: UTF8.self)
            }
            guard !name.hasPrefix(".") else { continue }
            let type = item.pointee.d_type
            var info = stat()
            if type == DT_DIR {
                out.append(Entry(name: name, isDirectory: true))
            } else if type == DT_REG || type == DT_UNKNOWN {
                guard fstatat(dirfd(dir), name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR else { continue }
                out.append(Entry(name: name, isDirectory: kind == S_IFDIR, size: Int(info.st_size),
                                 modified: FileVersion(info)))
            }
        }
    }

    private static func entry(at path: String) -> Entry? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Entry(name: "", isDirectory: false, size: Int(info.st_size), modified: FileVersion(info))
    }

    // MARK: reading them

    /// A nonnegative byte count includes unchanged logs. A negative result means the source
    /// could not be checked on this pass, including a file being rewritten.
    private func read(_ transcript: Transcript) -> Int {
        if transcript.agent == .gemini { return readSession(transcript) }
        if transcript.path.hasSuffix(".zst") { return readCompressed(transcript) }
        var place = places[transcript.key] ?? Place(path: transcript.path, agent: transcript.agent, modified: FileVersion())
        if transcript.size < place.offset {
            // Never turn a truncated copy into a new cumulative session.
            if !place.provisional.isEmpty { return -1 }
            place.offset = 0
        }
        place.compressedSize = nil
        place.path = transcript.path
        place.modified = transcript.modified
        guard transcript.size > place.offset else {
            places[transcript.key] = place
            return transcript.size == 0 && contributions.values.contains(where: { $0.contains(transcript.key) }) ? -1 : 0
        }
        guard let handle = FileHandle(forReadingAtPath: transcript.path) else { return -1 }
        defer { try? handle.close() }
        let start = place.offset
        do { try handle.seek(toOffset: UInt64(place.offset)) } catch { return -1 }
        let chunk = 4 << 20
        var pending = Data()
        while true {
            let more: Bool = autoreleasepool {
                guard let data = try? handle.read(upToCount: chunk), !data.isEmpty else { return false }
                pending.append(data)
                let used = lines(in: pending, transcript.agent, &place)
                place.offset += used
                pending = Data(pending.dropFirst(used))  // a line longer than a chunk waits for the rest of itself
                return data.count == chunk
            }
            if !more { break }
        }
        let complete = finishTail(pending, transcript.agent, &place)
        places[transcript.key] = place
        return complete && place.offset >= transcript.size ? place.offset - start : -1
    }

    /// JSONL writers can close without a newline. Advance over a complete final object
    /// exactly once. An interrupted write remains at the previous boundary for retry.
    private func finishTail(_ pending: Data, _ agent: Agent, _ place: inout Place) -> Bool {
        guard !pending.isEmpty else { return true }
        if !pending.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) {
            struct Boundary: Decodable {}
            guard (try? decoder.decode(Boundary.self, from: pending)) != nil else { return false }
            _ = lines(in: pending + Data([10]), agent, &place)
        }
        place.offset += pending.count
        return true
    }

    /// A completed archive may contain additional records past the prefix we read while live.
    /// Keep the same cursor and provisional counts across the move. A failed stream must not
    /// change history or suppress a response ID when the complete archive becomes available.
    private func readCompressed(_ transcript: Transcript) -> Int {
        var place = places[transcript.key] ?? Place(path: transcript.path, agent: transcript.agent, modified: FileVersion())
        guard place.compressedSize != transcript.size || place.modified != transcript.modified else { return 0 }
        guard let (process, output) = Zstd.stream(URL(fileURLWithPath: transcript.path)) else { return -1 }
        let previous = counted
        let priorHistory = history
        let priorFailure = arithmeticFailure
        archiveInsertions = []
        defer { archiveInsertions = nil }
        var skip = place.offset
        let chunk = 4 << 20
        var pending = Data()
        var total = 0
        var failed = false
        while true {
            let more: Bool = autoreleasepool {
                let data: Data
                do {
                    guard let bytes = try output.read(upToCount: chunk), !bytes.isEmpty else { return false }
                    data = bytes
                } catch {
                    failed = true
                    try? output.close()
                    return false
                }
                total += data.count
                let consumed = min(skip, data.count)
                skip -= consumed
                guard consumed < data.count else { return true }
                pending.append(data.dropFirst(consumed))
                let used = lines(in: pending, transcript.agent, &place)
                pending = Data(pending.dropFirst(used))
                return true
            }
            if !more { break }
        }
        process.waitUntilExit()
        guard !failed, process.terminationStatus == 0, skip == 0, finishTail(pending, transcript.agent, &place) else {
            counted = previous
            history = priorHistory
            arithmeticFailure = priorFailure
            for key in archiveInsertions ?? [] { seen.remove(key) }
            return -1
        }
        place.path = transcript.path
        place.modified = transcript.modified
        place.offset = total
        place.compressedSize = transcript.size
        places[transcript.key] = place
        return total
    }

    private static let assistant = Array(#""assistant""#.utf8)
    private static let usage = Array(#""usage""#.utf8)
    private static let record = Array(#""token_usage_record""#.utf8)
    private static let tokenCount = Array(#""token_count""#.utf8)
    private static let modelCompleted = Array(#""model_completed""#.utf8)

    /// Counts the whole lines in `data`; returns the bytes they take, through the last newline.
    private func lines(in data: Data, _ agent: Agent, _ place: inout Place) -> Int {
        var wanted: [Range<Int>] = []
        var used = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            func has(_ needle: [UInt8], _ at: Int, _ count: Int) -> Bool {
                needle.withUnsafeBytes { memmem(base + at, count, $0.baseAddress, needle.count) != nil }
            }
            var start = 0
            while start < raw.count, let newline = memchr(base + start, 0x0A, raw.count - start) {
                let end = UnsafeRawPointer(newline) - base
                let length = end - start
                let keep = switch agent {
                case .claude: has(Self.assistant, start, length) && has(Self.usage, start, length)
                case .codex: has(Self.record, start, length) || has(Self.tokenCount, start, length)
                case .muse: has(Self.modelCompleted, start, length)
                case .gemini: false  // read whole, by readSession
                }
                if keep { wanted.append(start..<end) }
                start = end + 1
            }
            used = start
        }
        let base = data.startIndex
        var totals: [(TokenCount, Int)] = []  // Codex token_count differences, counted if the rollout has no records
        for range in wanted {
            let line = data[(base + range.lowerBound)..<(base + range.upperBound)]
            switch agent {
            case .claude: countClaude(line)
            case .codex: countCodex(line, &place, &totals)
            case .muse: countMuse(line)
            case .gemini: break
            }
        }
        if !place.codexRecords {
            for (tokens, time) in totals {
                let date = day(of: time)
                if !place.provisional[date, default: TokenCount()].accumulate(tokens) { arithmeticFailure = true }
                if !counted[date, default: DayTokens()][.codex].accumulate(tokens) { arithmeticFailure = true }
            }
        }
        return used
    }

    private struct ClaudeLine: Decodable {
        struct Message: Decodable {
            let id: String?
            let model: String?
            let usage: Usage?
        }
        struct Usage: Decodable {
            let input_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
            let output_tokens: Int?
        }
        let timestamp: String?
        let type: String?
        let uuid: String?
        let requestId: String?
        let message: Message?
    }

    private func countClaude(_ line: Data) {
        guard let entry = try? decoder.decode(ClaudeLine.self, from: line) else { return rejectUsageRow() }
        guard entry.type == "assistant", let message = entry.message,
              let usage = message.usage, message.model != "<synthetic>" else { return }
        guard let time = entry.timestamp.flatMap(LocalDay.seconds(iso:)) else { return rejectUsageRow() }
        guard usage.input_tokens != nil || usage.output_tokens != nil ||
                usage.cache_read_input_tokens != nil || usage.cache_creation_input_tokens != nil
        else { return rejectUsageRow(at: time) }
        let counts = Reply(time: time, creditedDay: day(of: time), input: usage.input_tokens ?? 0,
                           cacheWrite: usage.cache_creation_input_tokens ?? 0,
                           cacheRead: usage.cache_read_input_tokens ?? 0, output: usage.output_tokens ?? 0)
        guard [counts.input, counts.cacheWrite, counts.cacheRead, counts.output].allSatisfy({ (0...Int.max / 4).contains($0) })
        else { return rejectUsageRow(at: time) }
        // An event UUID identifies a fragment, not the whole reply. Never certify
        // a provider match without a stable reply or request identity.
        let hasMessage = message.id?.isEmpty == false
        let hasRequest = entry.requestId?.isEmpty == false
        if comparisonZone != nil && !hasMessage && !hasRequest { return rejectUsageRow(at: time) }
        // Message IDs remain stable when only some streamed rows include the request ID.
        // Keep each fallback in its own namespace. Do not retain provider identifiers.
        var hasher = Hasher()
        if let id = message.id, !id.isEmpty {
            hasher.combine("claude.message")
            hasher.combine(id)
        } else if let request = entry.requestId, !request.isEmpty {
            hasher.combine("claude.request")
            hasher.combine(request)
        } else if let uuid = entry.uuid, !uuid.isEmpty {
            hasher.combine("claude.event")
            hasher.combine(uuid)
        } else {
            return add(TokenCount(input: counts.input + counts.cacheWrite, cached: counts.cacheRead, output: counts.output),
                       .claude, at: time)
        }
        let key = hasher.finalize()
        // If one request maps to several counting keys (including a request-only
        // fallback), even identical category totals can hide duplicate billing units.
        if comparisonZone != nil, let request = entry.requestId, !request.isEmpty {
            let alias = request.hashValue
            if let previous = comparisonClaudeRequests[alias], previous != key { return rejectUsageRow(at: time) }
            comparisonClaudeRequests[alias] = key
        }
        if seen.insert(key).inserted {
            recent[key] = counts
            add(TokenCount(input: counts.input + counts.cacheWrite, cached: counts.cacheRead, output: counts.output), .claude,
                at: time)
        } else if var known = recent[key] {
            // A copied or delayed fragment can predate the first line we saw. Move the
            // already counted portion once, then add only growth on the earliest day.
            if time < known.time {
                let oldDay = known.creditedDay
                if oldDay != counts.creditedDay {
                    let prior = TokenCount(input: known.input + known.cacheWrite, cached: known.cacheRead,
                                           output: known.output)
                    if !counted[oldDay, default: DayTokens()][.claude].accumulate(TokenCount() - prior) { arithmeticFailure = true }
                    // Drop this process's provisional maximum, preserving pre-existing history.
                    history?[oldDay]?[.claude] = claudeFloor[oldDay] ?? TokenCount()
                    known.creditedDay = counts.creditedDay
                    if !counted[known.creditedDay, default: DayTokens()][.claude].accumulate(prior) { arithmeticFailure = true }
                }
                known.time = time
                recent[key] = known
            }
            let grown = TokenCount(input: max(0, counts.input - known.input) + max(0, counts.cacheWrite - known.cacheWrite),
                                   cached: max(0, counts.cacheRead - known.cacheRead), output: max(0, counts.output - known.output))
            guard grown.total > 0 else { return }
            known.input = max(known.input, counts.input)
            known.cacheWrite = max(known.cacheWrite, counts.cacheWrite)
            known.cacheRead = max(known.cacheRead, counts.cacheRead)
            known.output = max(known.output, counts.output)
            recent[key] = known
            if !counted[known.creditedDay, default: DayTokens()][.claude].accumulate(grown) { arithmeticFailure = true }
        }
    }

    private struct CodexLine: Decodable {
        struct Payload: Decodable {
            let type: String?
            let response_id: String?
            let usage: Usage?  // token_usage_record: this response's tokens
            let info: Info?  // token_count: the session's tokens so far
        }
        struct Info: Decodable {
            let total_token_usage: Usage?
        }
        /// OpenAI counts cached input as part of the input, and reasoning as part of the output.
        struct Usage: Decodable {
            let input_tokens: Int?
            let cached_input_tokens: Int?
            let output_tokens: Int?

            var tokens: TokenCount? {
                let cached = cached_input_tokens ?? 0
                guard let input = input_tokens, let output = output_tokens,
                      (0...Int.max / 4).contains(input), (0...Int.max / 4).contains(output),
                      (0...input).contains(cached) else { return nil }
                return TokenCount(input: input - cached, cached: cached, output: output)
            }
        }
        let timestamp: String?
        let type: String?
        let payload: Payload?
    }

    private func countCodex(_ line: Data, _ place: inout Place, _ totals: inout [(TokenCount, Int)]) {
        guard let entry = try? decoder.decode(CodexLine.self, from: line) else { return rejectUsageRow() }
        // Startup token_count events can carry only rate limits, without any usage.
        guard entry.type == "token_usage_record" ||
                (entry.payload?.type == "token_count" && entry.payload?.info?.total_token_usage != nil) else { return }
        guard let payload = entry.payload, let time = entry.timestamp.flatMap(LocalDay.seconds(iso:))
        else { return rejectUsageRow() }
        if entry.type == "token_usage_record" {
            guard let tokens = payload.usage?.tokens else { return rejectUsageRow(at: time) }
            guard tokens.total > 0 else { return }
            // A response record supersedes the entire rollout's cumulative fallback, even across
            // refreshes or read chunks. Never subtract a different rollout or a prior archive.
            if !place.codexRecords {
                for (date, fallback) in place.provisional {
                    if !counted[date, default: DayTokens()][.codex].accumulate(TokenCount() - fallback) { arithmeticFailure = true }
                    history?[date]?[.codex] = codexFloor[date] ?? TokenCount()
                }
                place.provisional.removeAll()
                place.codexRecords = true
            }
            if let id = payload.response_id, !id.isEmpty {
                let key = ("codex:" + id).hashValue
                checkComparisonEvent(key, tokens, at: time)
                guard seen.insert(key).inserted else { return }
                archiveInsertions?.append(key)
            }
            add(tokens, .codex, at: time)
        } else {
            guard let total = payload.info?.total_token_usage?.tokens else { return rejectUsageRow(at: time) }
            guard time >= place.codexTime else { return }
            let before = place.codexTotal
            // A cache reclassification can decrease the uncached part without resetting the session.
            // Ignore regressions unless the provider explicitly reports a new zero baseline.
            let gross = total.input + total.cached - before.input - before.cached
            let output = total.output - before.output
            guard total.total == 0 || (gross >= 0 && output >= 0) else { return }
            place.codexTime = time
            if total.total == 0 {
                place.codexTotal = TokenCount()
                place.codexDay = nil
                return
            }
            let date = day(of: time)
            if place.codexDay != date {
                place.codexDay = date
                place.codexDayStart = before
            }
            // Reclassify earlier input in this day's current segment, never another
            // rollout, a previous calendar day or a segment before an explicit reset.
            // A missing cache field doesn't establish that previous reads were zero.
            let base = place.codexDayStart
            let dayInput = total.input + total.cached - base.input - base.cached
            let reported = payload.info?.total_token_usage?.cached_input_tokens ?? before.cached
            let credited = base.cached + min(dayInput, max(0, reported - base.cached))
            let cached = credited - before.cached
            place.codexTotal = TokenCount(input: total.input + total.cached - credited,
                                          cached: credited, output: total.output)
            guard gross > 0 || output > 0 || cached != 0 else { return }
            totals.append((TokenCount(input: gross - cached, cached: cached, output: output), time))
        }
    }

    /// Gemini CLI writes a session's file over as it grows: when its size or time changes, it is read whole, and what
    /// it counts replaces what it counted before. A reply's `tokens` may count the cached input inside the input: when
    /// the total adds up that way, the cached part is taken out of the input.
    private func readSession(_ transcript: Transcript) -> Int {
        if let known = places[transcript.key], known.offset == transcript.size, known.modified == transcript.modified {
            return 0
        }
        guard let data = FileManager.default.contents(atPath: transcript.path),
              let session = try? decoder.decode(GeminiSession.self, from: data),
              let messages = session.messages
        else { return -1 }  // being written: the next scan tries again
        var replies: [String: GeminiSession.Message] = [:]  // by id: a later copy replaces an earlier one
        var unnamed: [GeminiSession.Message] = []
        for message in messages where message.tokens != nil && !(message.model ?? "").isEmpty {
            if let id = message.id, !id.isEmpty { replies[id] = message } else { unnamed.append(message) }
        }
        var readings = [Int: GeminiReading]()
        for (index, message) in (Array(replies.values) + unnamed).enumerated() {
            guard let tokens = message.tokens?.count,
                  let time = (message.timestamp ?? session.startTime).flatMap(LocalDay.seconds(iso:))
            else { return -1 }
            var key = Hasher()
            if let sessionID = session.sessionId, !sessionID.isEmpty, let id = message.id, !id.isEmpty {
                key.combine("gemini.reply")
                key.combine(sessionID)
                key.combine(id)
            } else {
                // Without both identifiers, equal amounts do not establish a duplicate.
                key.combine("gemini.file")
                key.combine(transcript.key)
                key.combine(index)
            }
            let date = day(of: time)
            readings[key.finalize()] = GeminiReading(day: date, tokens: tokens)
        }
        // Only a fully validated session can replace the previous sample or advance its cursor.
        places[transcript.key] = Place(path: transcript.path, agent: .gemini, modified: transcript.modified,
                                       offset: transcript.size)
        sessions[transcript.key] = readings
        geminiDirty = true
        return data.count
    }

    /// Reconcile once per changed batch. Never add a second copy to retained
    /// history, even temporarily. A conflicting pair has no authoritative winner.
    private func reconcileGemini(today: Int) {
        var unique = [Int: GeminiReading]()
        var conflicts = Set<Int>()
        geminiConflicts.removeAll()
        lastGeminiConflictDay = Int.min
        for day in contributions.keys {
            contributions[day] = contributions[day]?.filter { places[$0]?.agent != .gemini }
        }
        for (path, readings) in sessions {
            for (id, reading) in readings {
                if reading.day == today { contributions[today, default: []].insert(path) }
                if let prior = unique[id] {
                    if prior != reading {
                        conflicts.insert(id)
                        lastGeminiConflictDay = max(lastGeminiConflictDay, prior.day, reading.day)
                    }
                } else {
                    unique[id] = reading
                }
            }
        }
        if !conflicts.isEmpty {
            for (path, readings) in sessions where !conflicts.isDisjoint(with: readings.keys) {
                geminiConflicts.insert(path)
            }
        }
        for day in geminiTotal.keys { counted[day]?[.gemini] = TokenCount() }
        geminiTotal.removeAll()
        for (id, reading) in unique where !conflicts.contains(id) && reading.tokens.total > 0 {
            if !geminiTotal[reading.day, default: TokenCount()].accumulate(reading.tokens) { arithmeticFailure = true }
        }
        for (day, value) in geminiTotal { counted[day, default: DayTokens()][.gemini] = value }
    }

    private struct GeminiSession: Decodable {
        struct Message: Decodable {
            let id: String?
            let timestamp: String?
            let model: String?
            let tokens: Tokens?
        }
        /// `thoughts` (reasoning) and `tool` (tool-use prompts) are counted apart from `input` and `output`.
        struct Tokens: Decodable {
            let input: Int?
            let output: Int?
            let cached: Int?
            let thoughts: Int?
            let tool: Int?
            let total: Int?

            var count: TokenCount? {
                guard input != nil || output != nil || cached != nil || thoughts != nil || tool != nil else { return nil }
                let input = input ?? 0, cached = cached ?? 0, output = output ?? 0
                let thoughts = thoughts ?? 0, tool = tool ?? 0
                guard [input, cached, output, thoughts, tool].allSatisfy({ (0...Int.max / 5).contains($0) }) else { return nil }
                guard cached == 0 || total != nil else { return nil }
                let base = input + output + thoughts + tool
                // Both formats occur. A conflicting total cannot establish cache inclusion.
                if let total, total != base && total != base + cached { return nil }
                let included = total == base ? cached : 0
                guard included <= input else { return nil }
                return TokenCount(input: input - included + tool, cached: cached, output: output + thoughts)
            }
        }
        let sessionId: String?
        let startTime: String?
        let messages: [Message]?
    }

    private struct MuseLine: Decodable {
        struct Stream: Decodable {
            let id: String?
        }
        struct Payload: Decodable {
            let event: Event?
        }
        struct Event: Decodable {
            let kind: String?
            let model: String?
            let usage: Usage?
        }
        /// Muse counts cached input inside the input, and reasoning inside the output.
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cached_tokens: Int?
            let cache_read_tokens: Int?
            let cache_write_tokens: Int?
        }
        let stream: Stream?
        let sequence: Int?
        let recorded_at: Int?  // microseconds since 1970
        let payload_type: String?
        let payload: Payload?
    }

    /// One `model_completed` event: one model call. A parent session's `workflow_child_lifecycle` totals repeat its
    /// subagents' calls, which their own logs count, so they are left out.
    private func countMuse(_ line: Data) {
        guard let entry = try? decoder.decode(MuseLine.self, from: line) else { return rejectUsageRow() }
        guard entry.payload_type == "runtime.session", let event = entry.payload?.event,
              event.kind == "model_completed", let usage = event.usage else { return }
        guard let recorded = entry.recorded_at,
              usage.input_tokens != nil || usage.output_tokens != nil || usage.cache_write_tokens != nil
        else { return rejectUsageRow() }
        let time = recorded >= 1_000_000_000_000_000 ? recorded / 1_000_000  // microseconds
            : recorded >= 1_000_000_000_000 ? recorded / 1000  // milliseconds
            : recorded
        guard time >= 1_000_000_000 else { return rejectUsageRow() }
        // A malformed first copy must not consume the sequence of a later valid event.
        let input = usage.input_tokens ?? 0, output = usage.output_tokens ?? 0
        let cached = usage.cache_read_tokens ?? usage.cached_tokens ?? 0
        let written = usage.cache_write_tokens ?? 0
        guard [input, output, written].allSatisfy({ (0...Int.max / 4).contains($0) }),
              (0...input).contains(cached) else { return rejectUsageRow(at: time) }
        let tokens = TokenCount(input: input - cached + written, cached: cached, output: output)
        guard tokens.total > 0 else { return }
        if let session = entry.stream?.id, let sequence = entry.sequence {  // an event written twice counts once
            var hasher = Hasher()
            hasher.combine("muse")
            hasher.combine(session)
            hasher.combine(sequence)
            let key = hasher.finalize()
            checkComparisonEvent(key, tokens, at: time)
            guard seen.insert(key).inserted else { return }
        }
        add(tokens, .muse, at: time)
    }

    private func add(_ tokens: TokenCount, _ agent: Agent, at time: Int) {
        guard tokens.total > 0 else { return }
        if !counted[day(of: time), default: DayTokens()][agent].accumulate(tokens) { arithmeticFailure = true }
    }

    /// The local day of a time in the logs. This Mac's UTC offset is looked up once per quarter-hour of them: offsets
    /// change on quarter-hours.
    private func day(of time: Int) -> Int {
        let block = LocalDay.floorDiv(time, 900)
        if block != zoneBlock {
            zoneBlock = block
            zoneOffset = (comparisonZone ?? .current).secondsFromGMT(for: Date(timeIntervalSince1970: Double(block * 900)))
        }
        return LocalDay.floorDiv(time + zoneOffset, 86_400)
    }

    // MARK: the history file

    private struct HistoryFile: Codable {
        var days: [String: DayTokens]
    }

    // Each day has already been checked. Keep every subset sum representable too.
    private static func fits(_ days: [Int: DayTokens]) -> Bool {
        var remaining = Int.max
        for day in days.values {
            for count in day.agents.values {
                guard count.total <= remaining else { return false }
                remaining -= count.total
            }
        }
        return true
    }

    private static func load(_ file: URL) -> (days: [Int: DayTokens], damaged: Bool) {
        guard FileManager.default.fileExists(atPath: file.path) else { return ([:], false) }
        var days: [Int: DayTokens] = [:]
        if let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode(HistoryFile.self, from: data) {
            for (key, tokens) in decoded.days {
                guard let day = LocalDay.day(key: key) else { continue }
                var remaining = Int.max
                guard tokens.agents.values.allSatisfy({ count in
                    for value in [count.input, count.cached, count.output] {
                        guard (0...remaining).contains(value) else { return false }
                        remaining -= value
                    }
                    return true
                }) else { continue }
                days[day] = tokens
            }
            guard fits(days) else { return ([:], true) }
            return (days, days.count != decoded.days.count)
        }
        return (days, true)
    }

    /// Preserve damaged rows before writing valid days back. A failed backup defers the write.
    private static func backup(_ file: URL) -> Bool {
        var aside = file.appendingPathExtension("unreadable")
        if FileManager.default.fileExists(atPath: aside.path) {
            aside = aside.appendingPathExtension(UUID().uuidString)
        }
        do {
            try FileManager.default.copyItem(at: file, to: aside)
            log("tokens: preserved unreadable history as \(aside.lastPathComponent)")
        } catch {
            log("tokens: could not back up unreadable history; deferring save")
            return false
        }
        return true
    }

    private static func store(_ days: [Int: DayTokens], to file: URL) -> Bool {
        let body = HistoryFile(days: Dictionary(uniqueKeysWithValues: days.map { (LocalDay.key($0.key), $0.value) }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(body).write(to: file, options: .atomic)
            return true
        } catch {
            log("tokens: could not save \(file.path): \(error.localizedDescription)")
            return false
        }
    }
}

/// Counts the tokens Claude Code and Codex use on this Mac (TokenScanner), while the tokens page is on.
@MainActor
final class TokensService {
    private let dash: Dashboard
    private var current: Config.Tokens?
    private var scanner: TokenScanner?
    private(set) var activeScan: Date?
    private var scannedAt = Date.distantPast
    private var showing = false

    init(dash: Dashboard) {
        self.dash = dash
    }

    func apply(_ cfg: Config.Tokens, enabled: Bool) {
        let wanted = enabled ? cfg : nil
        guard wanted != current else { return }
        current = wanted
        scanner = wanted.map { TokenScanner($0) }
        scannedAt = .distantPast  // the next tick reads it all
        dash.tokens = nil  // Never publish the previous source while the replacement is scanning.
    }

    /// Discard a result that started before sleep and rescan before publishing on wake.
    func resume() {
        scannedAt = .distantPast
        dash.tokens = nil
    }

    /// On the clock tick: a scan as the tokens page comes up and every 10 s while it shows, so its count keeps up with
    /// the agents; otherwise every 5 min, which keeps the rotation and the history file current.
    func tick() {
        let onPage = dash.page == .tokens
        defer { showing = onPage }
        guard let scanner, activeScan == nil else { return }
        let now = Date()
        let age = now.timeIntervalSince(scannedAt)
        guard age < 0 || age >= (onPage ? 10 : 300) || (onPage && !showing)
            || !Calendar.current.isDate(scannedAt, inSameDayAs: now) else { return }
        activeScan = now
        scannedAt = now
        Task(priority: .utility) {
            let history = await scanner.refresh(now: now, save: true)
            activeScan = nil
            guard self.scanner === scanner, scannedAt == now else { return }  // the settings changed while it ran
            if history != dash.tokens { dash.tokens = history }
        }
    }

    /// For `deskdash snapshot`: one scan, without touching the history file.
    func scanOnce(_ cfg: Config.Tokens) async {
        dash.tokens = await TokenScanner(cfg).refresh(save: false)
    }

    /// `deskdash tokens --watch`: today's count, a line each time it changes, as the page would show it.
    static func watch(_ cfg: Config.Tokens) async {
        let scanner = TokenScanner(cfg)
        let number = IntegerFormatStyle<Int>().locale(Locale(identifier: "en_US"))
        func agents(_ day: DayTokens) -> String {
            TokenAgent.allCases.filter { day[$0].total > 0 }.map { "  \($0.rawValue) \(day[$0].total.formatted(number))" }.joined()
        }
        var last: DayTokens?
        var lastDay: Int?
        var unavailable = false
        print("Counting today's tokens every 10 s, as the tokens page does while it shows. Control-C stops.")
        while !Task.isCancelled {
            let history = await scanner.refresh(save: false)
            let now = Date()
            let day = LocalDay.of(now)
            guard history.verified(at: now) else {
                if !unavailable { print(history.scanWarning ?? Words.t("Usage unavailable")) }
                unavailable = true
                last = nil
                try? await Task.sleep(for: .seconds(10))
                continue
            }
            unavailable = false
            if lastDay != day { last = nil; lastDay = day }
            let today = history.on(day)
            if let before = last, today != before {
                let delta = today.total - before.total
                let sign = delta > 0 ? "+" : ""
                print("\(now.formatted(date: .omitted, time: .standard))  today \(today.total.formatted(number))"
                    + "  (\(sign)\(delta.formatted(number)))" + agents(today))
            } else if last == nil {
                print("today \(today.total.formatted(number))" + agents(today))
            }
            last = today
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// `deskdash tokens`: each day with any use, oldest first, with a column for each agent that has any, then what the
    /// tokens page shows.
    static func report(_ cfg: Config.Tokens) async -> String {
        let history = await TokenScanner(cfg).refresh(save: false)
        let today = LocalDay.of(Date())
        let number = IntegerFormatStyle<Int>().locale(Locale(identifier: "en_US"))
        func column(_ text: String, _ width: Int = 16) -> String {
            String(repeating: " ", count: max(0, width - text.count)) + text
        }
        let agents = TokenAgent.allCases.filter { agent in history.days.values.contains { $0[agent].total > 0 } }
        var lines = ["date      " + agents.map { column($0.rawValue) }.joined() + column("total") + column("new input")
            + column("cached") + column("output")]
        if let warning = history.scanWarning { lines.insert(warning, at: 0) }
        for day in history.days.keys.sorted() {
            let d = history.on(day)
            guard d.total > 0 else { continue }
            lines.append(LocalDay.key(day) + agents.map { column(d[$0].total.formatted(number)) }.joined()
                + [d.total, d.all.input, d.all.cached, d.all.output].map { column($0.formatted(number)) }.joined())
        }
        let streak = history.streak(through: today)
        lines.append("")
        let current = history.verified(at: Date()) ? Fmt.tokens(history.on(today).total) : Words.t("Usage unavailable")
        lines.append("today \(current) · 7 days \(Fmt.tokens(history.sum(today - 6...today).total))"
            + " · 30 days \(Fmt.tokens(history.sum(today - 29...today).total)) · all time \(Fmt.tokens(history.allTime))"
            + " · streak \(streak) day\(streak == 1 ? "" : "s")")
        return lines.joined(separator: "\n")
    }
}
