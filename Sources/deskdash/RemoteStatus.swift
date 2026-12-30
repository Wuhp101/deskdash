import Foundation

// Other Macs (docs/widgets-plan.md, design decision 8; docs/other-macs.md). Each Mac writes a small status file into a
// folder the owner's own sync already shares between their Macs (iCloud Drive, Dropbox, Syncthing, a NAS share), and
// reads the others' files there. No ports, no accounts: the folder is the whole protocol.
//
//   <folder>/<machine id>.json    a RemoteStatus, written atomically by `deskdash widgets` or the dock dashboard
//
// This file is compiled into the package, the widget extension and its host app, so it uses Foundation only. Writing
// is the package's (Share.swift); reading the folder is here, so the host app's Macs tab lists it the same way.

/// What one Mac tells the others. Versioned; everything after `written` is optional when decoding, so a file from a
/// newer or older deskdash still reads, as far as it goes. Dates are milliseconds since 1970, as in the widgets' feed.
struct RemoteStatus: Codable, Equatable, Sendable, Identifiable {
    static let version = 1
    /// A Mac whose file is older than this shows as offline, with when it was last heard from. A Mac that says it writes
    /// less often (`every`, on battery or while nobody looks at it) gets two minutes past its own interval.
    static let offlineAfter: TimeInterval = 5 * 60
    /// A Mac not heard from in this long is left out of the widgets (its file stays, and the app's Macs tab lists it).
    static let forgetAfter: TimeInterval = 30 * 86400

    var version = RemoteStatus.version
    /// The machine id: the file's name, stable across renames of the Mac (Share.swift's `MachineID`).
    var id: String
    /// What it calls itself: `share.name`, or the computer's name.
    var name: String
    var written: Date
    /// Seconds between writes at its current pace: 60, or 300 on battery or while nobody looks at it.
    var every: Double?
    /// CPU, GPU, temperature, memory, storage and the 10-minute histories, as its own system page has them (without
    /// the busiest processes' names).
    var system: WidgetFeed.System?
    var battery: WidgetFeed.Battery?
    var agents: Agents?
    var models: [ModelSample]?
    /// The sessions themselves (name, project, state), only with `share.sessionNames`.
    var sessions: [WidgetFeed.Session]?
    var tokens: Tokens?
    // Optional, only when usage sharing is enabled. No paths or provider names.
    enum UsageGap: String, Codable, Sendable { case incomplete, noRecords, scanning, unverified }
    var usageGap: UsageGap?
    /// Its meters (Claude's and Codex's windows, its meter files), each with the `updatedAt` its source gave.
    var meters: MeterList?
    /// The build it runs: which commit, from when. Missing in files from builds before 2026-12-11, and in a build made
    /// outside a git checkout.
    var build: Build?

    enum PhoneDelivery: String, Codable, Sendable { case direct, relayed }
    var phoneDelivery: PhoneDelivery?
    /// Local cache only. This marks the first successful read of this source sample on this receiver.
    /// It cannot establish when the network delivered the file.
    var observedAt: Date?

    /// These fields are local even when a previous release or another device supplies the report.
    func sanitized() -> RemoteStatus {
        var report = self
        report.observedAt = nil
        report.tokens = tokens.flatMap { $0.week >= $0.today ? $0.publishable : nil }
        if report.tokens != nil { report.usageGap = nil }
        report.system?.top = []
        if let volumes = system?.volumes {
            report.system?.volumes = volumes.map { volume in
                var clean = volume
                clean.name = ""
                clean.others = []
                return clean
            }
        }
        report.sessions = sessions?.map { session in
            var clean = session
            clean.detail = nil
            return clean
        }
        if let meters {
            report.meters = MeterList(meters.all.map { meter in
                var shared = meter
                shared.source = nil
                shared.reportedBy = nil
                return shared
            })
        }
        return report
    }

    func encodedReport(delivery: PhoneDelivery?) throws -> Data {
        var report = sanitized()
        report.phoneDelivery = delivery
        return try RemoteFolder.checkedPayload(Self.coder().0.encode(report))
    }

    /// A build of deskdash, as the build scripts stamp it into the bundle's Info.plist (`DeskdashCommit`,
    /// `DeskdashCommitDate`, seconds since 1970).
    struct Build: Codable, Equatable, Sendable {
        var commit: String
        var date: Date
        var release: Int64? = nil  // private signed bundles only, comparable with updates' receipts

        /// The running bundle's; nil when it was not stamped.
        static var current: Build? {
            let info = Bundle.main.infoDictionary ?? [:]
            guard let commit = info["DeskdashCommit"] as? String, !commit.isEmpty,
                  let seconds = Double(info["DeskdashCommitDate"] as? String ?? "") else { return nil }
            return Build(commit: commit, date: Date(timeIntervalSince1970: seconds), release: info["DeskdashRelease"] as? Int64)
        }

        /// An older commit than `other`'s: a Mac on it lacks what `other` has.
        func behind(_ other: Build) -> Bool { commit != other.commit && date < other.date }
    }

    /// How many sessions are in each state.
    struct Agents: Codable, Equatable, Sendable {
        var waiting = 0
        var working = 0
        var done = 0
        var other = 0
        var idle = 0

        // Older readers still count these sessions once in "other". Fixed keys keep
        // session names, custom labels and identifiers out of anonymous summaries.
        struct Outcomes: Codable, Equatable, Sendable {
            var failed = 0
            var interrupted = 0
            var cancelled = 0
            var replyEnded = 0
        }
        var outcomes: Outcomes?

        mutating func record(_ state: String) {
            switch state {
            case "waiting": waiting += 1
            case "working": working += 1
            case "done": done += 1
            case "idle": idle += 1
            default:
                other += 1
                var values = outcomes ?? Outcomes()
                switch state {
                case "failed": values.failed += 1
                case "interrupted": values.interrupted += 1
                case "cancelled": values.cancelled += 1
                case "replyEnded": values.replyEnded += 1
                default: return
                }
                outcomes = values
            }
        }

        /// "Other" also carries known terminal outcomes from newer senders.
        var uncertain: Bool { counts.contains { $0.0 == "unknown" && $0.1 > 0 } }

        var counts: [(String, Int)] {
            let basic = [("waiting", waiting), ("working", working), ("done", done), ("idle", idle)]
            guard let outcomes else { return basic + [("unknown", other)] }
            let detail = [("failed", outcomes.failed), ("interrupted", outcomes.interrupted),
                          ("cancelled", outcomes.cancelled), ("replyEnded", outcomes.replyEnded)]
            var remaining = other
            for (_, value) in detail {
                guard value >= 0, value <= remaining else { return basic + [("unknown", other)] }
                remaining -= value
            }
            return basic + detail + [("unknown", remaining)]
        }

        init(waiting: Int = 0, working: Int = 0, done: Int = 0, idle: Int = 0) {
            (self.waiting, self.working, self.done, self.idle) = (waiting, working, done, idle)
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard !c.allKeys.isEmpty, try c.allKeys.contains(where: { key in
                if key == .outcomes { return false }
                return try !c.decodeNil(forKey: key)
            }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Missing activity counts"))
            }
            outcomes = try? c.decodeIfPresent(Outcomes.self, forKey: .outcomes)
            waiting = try c.decodeIfPresent(Int.self, forKey: .waiting) ?? 0
            working = try c.decodeIfPresent(Int.self, forKey: .working) ?? 0
            other = try c.decodeIfPresent(Int.self, forKey: .other) ?? 0
            done = try c.decodeIfPresent(Int.self, forKey: .done) ?? 0
            idle = try c.decodeIfPresent(Int.self, forKey: .idle) ?? 0
        }
    }

    /// Counts are the complete report. Older senders may only provide individual sessions.
    var reportedActivity: Agents? {
        if let agents {
            var remaining = Int.max
            for count in [agents.waiting, agents.working, agents.done, agents.idle, agents.other] {
                guard count >= 0, count <= remaining else { return nil }
                remaining -= count
            }
            return agents
        }
        guard let sessions, !sessions.isEmpty else { return nil }
        var a = Agents()
        for session in sessions {
            guard session.since <= written else { return nil }
            a.record(session.state)
        }
        return a
    }

    struct Tokens: Codable, Equatable, Sendable {
        var today = 0
        /// The last 7 days, today included.
        var week = 0
        /// Today's by agent (claude, codex, gemini, muse), and the 7 days'.
        var byAgent: [String: Int] = [:]
        var weekByAgent: [String: Int] = [:]
        /// Absolute boundaries avoid transmitting a location or a time zone name.
        var scanned: Date?
        var dayStart: Date?
        var weekStart: Date?

        /// Validate all counts before stripping unknown labels. A custom history key might be a
        /// project or account name. Its usage stays in the total without forwarding that string.
        var publishable: Self? {
            guard today >= 0, week >= today else { return nil }
            var dailyRoom = today
            var weeklyRoom = week
            for value in weekByAgent.values {
                guard (0...weeklyRoom).contains(value) else { return nil }
                weeklyRoom -= value
            }
            for (key, value) in byAgent {
                guard (0...dailyRoom).contains(value) else { return nil }
                dailyRoom -= value
                // The same tool's week includes today. Missing weekly labels can
                // still fit in the unclassified remainder, but only spend it once.
                if let cumulative = weekByAgent[key] {
                    guard value <= cumulative else { return nil }
                } else {
                    guard value <= weeklyRoom else { return nil }
                    weeklyRoom -= value
                }
            }
            var result = self
            result.byAgent = byAgent.filter { TokenAgent(rawValue: $0.key) != nil }
            result.weekByAgent = weekByAgent.filter { TokenAgent(rawValue: $0.key) != nil }
            return result
        }

        mutating func stamp(at date: Date, calendar: Calendar = .current) {
            let start = calendar.startOfDay(for: date)
            dayStart = start
            weekStart = calendar.date(byAdding: .day, value: -6, to: start)
        }

        init(today: Int, week: Int, byAgent: [String: Int], weekByAgent: [String: Int]) {
            (self.today, self.week, self.byAgent, self.weekByAgent) = (today, week, byAgent, weekByAgent)
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            scanned = try c.decodeIfPresent(Date.self, forKey: .scanned)
            dayStart = try c.decodeIfPresent(Date.self, forKey: .dayStart)
            weekStart = try c.decodeIfPresent(Date.self, forKey: .weekStart)
            today = try c.decode(Int.self, forKey: .today)
            week = try c.decode(Int.self, forKey: .week)
            byAgent = try c.decodeIfPresent([String: Int].self, forKey: .byAgent) ?? [:]
            weekByAgent = try c.decodeIfPresent([String: Int].self, forKey: .weekByAgent) ?? [:]
        }
    }

    init(id: String, name: String, written: Date, every: Double? = nil, system: WidgetFeed.System? = nil,
         battery: WidgetFeed.Battery? = nil, agents: Agents? = nil, models: [ModelSample]? = nil, sessions: [WidgetFeed.Session]? = nil,
         tokens: Tokens? = nil, meters: [Meter]? = nil, build: Build? = nil) {
        self.build = build
        self.id = id
        self.name = name
        self.written = written
        self.every = every
        self.system = system
        self.battery = battery
        self.agents = agents
        self.models = models
        self.sessions = sessions
        self.tokens = tokens
        self.meters = meters.map(MeterList.init)
    }

    /// `name` and `written` are required; a part that is missing or of another shape is left out, not the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        name = try c.decode(String.self, forKey: .name)
        written = try c.decode(Date.self, forKey: .written)
        every = try? c.decodeIfPresent(Double.self, forKey: .every)
        system = try? c.decodeIfPresent(WidgetFeed.System.self, forKey: .system)
        battery = try? c.decodeIfPresent(WidgetFeed.Battery.self, forKey: .battery)
        agents = try? c.decodeIfPresent(Agents.self, forKey: .agents)
        // A malformed or newer provider must not erase its valid neighbours.
        if var samples = try? c.nestedUnkeyedContainer(forKey: .models) {
            var valid = [ModelSample]()
            while !samples.isAtEnd, valid.count < 8 {
                guard let element = try? samples.superDecoder() else { break }
                if let sample = try? ModelSample(from: element), sample.supported(at: written) {
                    valid.append(sample)
                }
            }
            models = valid.isEmpty ? nil : valid
        }
        // Only legacy senders without an aggregate may use the session fallback.
        // A damaged aggregate plus a truncated list cannot establish a total.
        let invalidActivity = agents == nil && c.contains(.agents) && (try? c.decodeNil(forKey: .agents)) != true
        sessions = invalidActivity ? nil : try? c.decodeIfPresent([WidgetFeed.Session].self, forKey: .sessions)
        tokens = (try? c.decodeIfPresent(Tokens.self, forKey: .tokens))?.publishable
        if tokens == nil {
            if c.contains(.tokens), (try? c.decodeNil(forKey: .tokens)) != true {
                usageGap = .unverified
            } else {
                usageGap = try? c.decodeIfPresent(UsageGap.self, forKey: .usageGap)
            }
        }
        meters = try? c.decodeIfPresent(MeterList.self, forKey: .meters)
        build = try? c.decodeIfPresent(Build.self, forKey: .build)
        observedAt = try? c.decodeIfPresent(Date.self, forKey: .observedAt)
        phoneDelivery = try? c.decodeIfPresent(PhoneDelivery.self, forKey: .phoneDelivery)
    }

    /// Missing information in older reports does not establish a sharing preference.
    func currentUsageGap(at now: Date) -> UsageGap? {
        guard !offline(at: now), Calendar.current.isDate(written, inSameDayAs: now) else { return nil }
        if tokens != nil { return currentTokens(at: now) == nil ? .unverified : nil }
        return usageGap
    }

    /// Comparing weekly totals only makes sense for the same seven local calendar days.
    /// Old clients lack boundaries. Keep their same-day readings, flagged as unverified.
    func currentTokens(at now: Date, calendar: Calendar = .current) -> Tokens? {
        guard !offline(at: now), calendar.isDate(written, inSameDayAs: now), let tokens,
              tokens.today >= 0, tokens.week >= tokens.today else { return nil }
        if let scanned = tokens.scanned,
           !WidgetFeed.validScan(scanned, written: written, at: now, calendar: calendar) { return nil }
        let start = calendar.startOfDay(for: now)
        if tokens.dayStart != nil || tokens.weekStart != nil {
            guard tokens.dayStart == start, let week = calendar.date(byAdding: .day, value: -6, to: start),
                  tokens.weekStart == week else { return nil }
        }
        return tokens.publishable
    }

    /// How old a file may be before its Mac shows as offline.
    var offlineAfter: TimeInterval { max(Self.offlineAfter, (every ?? 60) + 120) }

    // Allow small differences between clocks. A bad clock must not win every subsequent merge.
    func plausible(at now: Date) -> Bool { written <= now + 120 }

    func preferred(over old: RemoteStatus) -> Bool {
        if written != old.written { return written > old.written }
        func rank(_ value: PhoneDelivery?) -> Int {
            switch value { case .direct: 2; case .relayed: 1; case nil: 0 }
        }
        return rank(phoneDelivery) > rank(old.phoneDelivery)
    }

    /// A repeated folder read is not a new observation. Preserve the earliest local read even when
    /// the direct copy of a relayed sample arrives later.
    func combined(with cached: RemoteStatus?, at now: Date) -> RemoteStatus {
        guard let cached, cached.id == id, cached.plausible(at: now) else { return self }
        var result = cached.preferred(over: self) ? cached : self
        if written == cached.written {
            result.observedAt = [observedAt, cached.observedAt].compactMap { $0 }.filter { $0 <= now }.min()
        }
        return result
    }

    /// iOS lets a phone widget read again every 15 to 30 minutes, later at times, and a Mac counts as silent after five.
    /// Judged at the moment it is drawn, every Mac on the widget went silent a few minutes after each read, whatever
    /// the Mac did. So a widget judges the Macs as of its last read, for this long, and says how old the figures are.
    static let widgetReadHolds: TimeInterval = 3600

    /// The moment to judge the Macs at, for a widget drawn at `now` from what was read at `read`.
    static func widgetMoment(read: Date, at now: Date) -> Date {
        read <= now && now.timeIntervalSince(read) <= widgetReadHolds ? read : now
    }

    /// Request redraws just after each boundary, even if the next iCloud read is deferred.
    /// Group transitions within the same second and keep the timeline bounded for large fleets.
    static func phoneTimeline(_ visible: [RemoteStatus], from now: Date) -> [Date] {
        // Past half an hour only so that the ages keep counting, should iOS not ask for a new timeline.
        var dates = Set((0...6).map { now + Double($0) * 300 } + [2700, widgetReadHolds + 1, 7200, 10800, 21600].map { now + $0 })
        for mac in visible where mac.plausible(at: now) {
            for delay in [0.0, 600.0] {
                let cutoff = mac.written + mac.offlineAfter + delay
                guard cutoff >= now, cutoff < now + 1800 else { continue }
                dates.insert(Date(timeIntervalSince1970: floor(cutoff.timeIntervalSince1970) + 1))
            }
        }
        if dates.count > 32 {
            return ((0...26).map { Double($0) * 60 } + [2700, widgetReadHolds + 1, 7200, 10800, 21600]).map { now + $0 }
        }
        return dates.sorted()
    }

    /// Installation history alone cannot attest to the version running now.
    func confirms(_ receipt: UpdateReceipt, at now: Date) -> Bool {
        receipt.outcome == .installed && receipt.valid(at: now) && build?.release == receipt.build && !offline(at: now)
    }

    func offline(at now: Date) -> Bool { !plausible(at: now) || now.timeIntervalSince(written) > offlineAfter }

    /// Missing a file update cannot establish whether the machine is powered off.
    func reportDelayed(at now: Date) -> Bool {
        plausible(at: now) && offline(at: now) && now.timeIntervalSince(written) <= offlineAfter + 600
    }

    /// The same, but for when it was written: two writes a minute apart with the same numbers are the same status.
    func sameAs(_ other: RemoteStatus) -> Bool {
        var a = self, b = other
        a.written = .distantPast
        b.written = .distantPast
        return a == b
    }

    static func coder() -> (JSONEncoder, JSONDecoder) {
        let (encoder, decoder) = WidgetFeed.coder()
        encoder.outputFormatting = [.sortedKeys]
        return (encoder, decoder)
    }
}

// MARK: meters across Macs

extension RemoteStatus {
    /// The account slot is part of the meter ID. For a matching ID, the newest timestamp among this Mac's
    /// and the others' wins. This Mac's meters come first, in this Mac's order and words (its name, label and group):
    /// a newer reading brings its numbers and its plan. A meter without `updatedAt` counts as oldest; on a tie this
    /// Mac's stays; a reading of another kind is not the same meter.
    ///
    /// Then the meters only another Mac has, as that Mac words them, in the order they are met: the plan is the
    /// person's, not the Mac's, so a Mac where an agent is never run (a laptop taken to work) still shows what is
    /// left of it, read by the Mac at home. One without `updatedAt` is left out, since nothing says how old it is.
    /// (What a Mac publishes is its own meters only, never these, so a meter cannot go round between Macs after
    /// the one that read it has dropped it.)
    static func merge(_ local: [Meter], _ remotes: [RemoteStatus], now: Date = Date()) -> [Meter] {
        let local = local.filter { ($0.updatedAt ?? .distantPast) <= now + 120 }
        let definitions = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newest: [String: Meter] = [:]
        var met: [String] = []
        for mac in remotes {
            for m in mac.meters?.all ?? [] {
                guard let updated = m.updatedAt, updated <= now + 120 else { continue }
                if let definition = definitions[m.id] ?? newest[m.id] {
                    guard definition.kind == m.kind, definition.unit == m.unit else { continue }
                }
                if newest[m.id] == nil { met.append(m.id) }
                if let kept = newest[m.id], (kept.updatedAt ?? .distantPast) >= (m.updatedAt ?? .distantPast) { continue }
                var received = m
                received.source = nil
                received.reportedBy = mac.name
                newest[m.id] = received
            }
        }
        let mine = Set(local.map(\.id))
        let theirs = met.filter { !mine.contains($0) }.compactMap { newest[$0] }.filter { $0.updatedAt != nil }
        return local.map { mine in
            guard let other = newest[mine.id], other.kind == mine.kind,
                  (other.updatedAt ?? .distantPast) > (mine.updatedAt ?? .distantPast) else { return mine }
            var m = mine
            m.reportedBy = other.reportedBy
            m.planBelowAlert = other.planBelowAlert
            m.value = other.value
            m.limit = other.limit
            m.resetsAt = other.resetsAt
            m.windowSeconds = other.windowSeconds
            m.updatedAt = other.updatedAt
            m.plan = other.plan ?? mine.plan
            return m
        } + theirs
    }
}

// MARK: the folder

/// Reading the shared folder: what each name in it is, and one pass over it.
enum RemoteFolder {
    /// The folder the app's "Use iCloud Drive" button sets (created only when pressed).
    static let iCloudDrive = "~/Library/Mobile Documents/com~apple~CloudDocs/deskdash"
    /// A status is a few KB; anything much larger is not one.
    static let maxBytes = 256 * 1024

    // Never replace a readable report with one the receiver must reject.
    static func checkedPayload(_ data: Data) throws -> Data {
        guard data.count <= maxBytes else { throw POSIXError(.EFBIG) }
        return data
    }

    enum Entry: Equatable, Sendable {
        /// `<id>.json`: a Mac's status (or a sync's conflict copy of one, "<id> 2.json": the id inside decides).
        case status(String)
        /// `.<id>.json.icloud`: iCloud Drive keeps only a placeholder until the file is asked for.
        case placeholder(String)
    }

    /// What a name in the folder is; nil for anything else (hidden files, a writer's temporary file, other files).
    static func entry(_ name: String) -> Entry? {
        let placeholder = ".json.icloud"
        if name.hasPrefix("."), name.hasSuffix(placeholder), name.count > 1 + placeholder.count {
            let id = String(name.dropFirst().dropLast(placeholder.count))
            return id.hasPrefix(".") ? nil : .placeholder(id)
        }
        guard !name.hasPrefix("."), name.hasSuffix(".json"), name.count > 5 else { return nil }
        return .status(String(name.dropLast(5)))
    }

    static func fileName(_ id: String) -> String { id + ".json" }

    /// One pass over the folder.
    struct Scan: Sendable {
        /// Every status read, this Mac's own left out, one per Mac (the newest, where a conflict copy repeats one).
        var macs: [RemoteStatus] = []
        /// Files not current yet, including readable copies with a newer version pending.
        var downloading: [String] = []
        /// A file that could not be read, by name, and why.
        var problems: [String: String] = [:]
        /// Whether the folder could be listed at all.
        var listed = false
        var decodedFiles = Set<String>()

        /// A file can finish downloading between the phone's wait and its scan.
        func pendingFiles(after wait: [String]) -> [String] {
            Set(downloading + wait).subtracting(decodedFiles).sorted()
        }

        /// Keep unavailable devices visible with their original timestamps.
        /// Only for display in the same folder, never for receipts or relay.
        func reconciled(with cached: [RemoteStatus], at now: Date) -> [RemoteStatus] {
            guard listed else { return [] }
            let previous = cached.filter { $0.plausible(at: now) }
            var next = macs.map { current in
                current.combined(with: previous.first { $0.id == current.id }, at: now)
            }
            for file in Array(problems.keys) + downloading {
                guard case .status(let id)? = RemoteFolder.entry(file), !next.contains(where: { $0.id == id }),
                      let kept = previous.first(where: { $0.id == id }) else { continue }
                next.append(kept)
            }
            return next.sorted { $0.id < $1.id }
        }
    }

    typealias DownloadStatus = (URL, URLResourceValues?) -> URLUbiquitousItemDownloadingStatus?

    /// Lists `folder`, skips `ownID`'s file, asks iCloud for any file that is only a placeholder, and decodes the rest.
    /// Never throws: a bad file is a problem, not a stop. It may wait on iCloud to bring a file down, so call it off the
    /// main thread.
    static func scan(_ folder: URL, ownID: String?, download: Bool = true, now: Date? = nil,
                     status: DownloadStatus = { _, values in values?.ubiquitousItemDownloadingStatus }) -> Scan {
        var scan = Scan()
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return scan }
        scan.listed = true
        var byID: [String: RemoteStatus] = [:]
        for name in names.sorted() {
            if Task.isCancelled { return Scan() }
            switch entry(name) {
            case nil:
                continue
            case .placeholder(let id):
                guard id != ownID else { continue }
                if download { requestDownload(folder.appendingPathComponent(fileName(id)), placeholder: folder.appendingPathComponent(name)) }
                scan.downloading.append(fileName(id))
            case .status(let id):
                guard id != ownID else { continue }
                let url = folder.appendingPathComponent(name)
                // A downloaded copy can still lag behind iCloud. Keep the previous
                // observation until the file is current, especially at a relay destination.
                let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .fileSizeKey, .isDirectoryKey])
                if values?.isDirectory == true { continue }
                if let state = status(url, values), state != .current {
                    if download { requestDownload(url, placeholder: nil) }
                    scan.downloading.append(name)
                    continue
                }
                if let size = values?.fileSize, size > maxBytes {
                    scan.problems[name] = "larger than \(maxBytes / 1024) KB: not read"
                    continue
                }
                let data: Data
                do {
                    data = try contents(url)
                } catch {
                    scan.problems[name] = unreadable(error)
                    continue
                }
                guard !data.isEmpty else {
                    scan.problems[name] = "empty: still being written, or still coming from the sync"
                    continue
                }
                do {
                    var mac = try coder().decode(RemoteStatus.self, from: data)
                    if mac.id.isEmpty { mac.id = id }
                    guard mac.id != ownID else { continue }
                    guard !mac.id.hasPrefix("."), !mac.id.contains("/"), !mac.id.contains("\0") else {
                        scan.problems[name] = "invalid device identifier"
                        continue
                    }
                    // A provider may block the read. Stamp the observation after
                    // decoding, never at the beginning of the download.
                    let observed = now ?? Date()
                    guard mac.plausible(at: observed) else {
                        scan.problems[name] = "report timestamp too far ahead"
                        continue
                    }
                    scan.decodedFiles.insert(name)
                    if let kept = byID[mac.id], !mac.preferred(over: kept) { continue }
                    // Never trust receipt times from another machine or a conflict copy.
                    mac.observedAt = observed
                    byID[mac.id] = mac
                } catch DecodingError.dataCorrupted(_) where data.last(where: { !Set(" \n\r\t".utf8).contains($0) }) != UInt8(ascii: "}") {
                    // Every writer writes atomically (SharePublisher), so a file cut short is one the sync is still
                    // bringing over (seen twice from the mini, 2026-12-08 and 12-11). The Mac keeps what it last said.
                    scan.problems[name] = "cut short: still coming from the sync; read again next pass"
                } catch {
                    scan.problems[name] = "not a status file: " + describe(error)
                }
            }
        }
        scan.macs = Array(byID.values)
        return scan
    }

    /// Why a file's bytes could not be had. macOS's own refusal is named: the folder lists and this Mac's own file
    /// reads (a program may read what it wrote), while the other Macs' files stay shut until the person at this Mac
    /// allows the folder's place (iCloud Drive, Documents, a network volume) to this program, in System Settings.
    static func unreadable(_ error: Error) -> String {
        let e = error as NSError
        let under = e.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix = e.domain == NSPOSIXErrorDomain ? e.code : (under?.domain == NSPOSIXErrorDomain ? under?.code : nil)
        if e.code == NSFileReadNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES) {
            return "macOS has not let deskdash read it: allow it in System Settings › Privacy & Security › Files & Folders"
        }
        let errno = posix.map { ", errno \($0)" } ?? ""
        return "could not be read: \(e.localizedDescription) (\(e.domain) \(e.code)\(errno))"
    }

    // Reject links before coordination (which can resolve them), then check the opened
    // descriptor again. A cloud provider can replace or grow a file after enumeration.
    static func validateFile(_ url: URL) throws {
        var info = stat()
        guard lstat(url.deletingLastPathComponent().path, &info) == 0 else { throw fileError(errno) }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadInvalidFileName) }
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return }
            throw fileError(errno)
        }
        try validateRegular(info)
    }

    private static func fileError(_ code: Int32) -> Error {
        if code == ENOENT { return CocoaError(.fileReadNoSuchFile) }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    private static func validateRegular(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadInvalidFileName) }
        guard info.st_size <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
    }

    static func boundedData(_ url: URL) throws -> Data {
        let dir = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw fileError(errno) }
        defer { close(dir) }
        let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw fileError(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw fileError(errno) }
        try validateRegular(info)
        var data = Data()
        while let part = try handle.read(upToCount: maxBytes + 1 - data.count), !part.isEmpty {
            data.append(part)
            guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        }
        return data
    }

    /// A status file's bytes. The other Macs' files are ones a sync keeps replacing, once a minute each, and a login
    /// job that runs in the background read them only now and then (a shell, and the same program opened as an app,
    /// read them every time): so the read is made the way a synced file is meant to be read. This thread may fetch a
    /// file whose data is not on this Mac at the moment, and when the plain read still fails, a coordinated read has
    /// the sync finish the version it is bringing down first. `wait` seconds at most, so that a sync that is stuck
    /// costs one pass, not the reader.
    static func contents(_ url: URL, wait: TimeInterval = 20) throws -> Data {
        let first: Error
        do {
            return try materializing { try boundedData(url) }
        } catch {
            first = error
        }
        try validateFile(url)
        final class Box: @unchecked Sendable {
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var data: Data?
            var error: Error?
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            var coordination: NSError?
            box.coordinator.coordinate(readingItemAt: url, options: [], error: &coordination) { at in
                do {
                    box.data = try materializing { try boundedData(at) }
                } catch {
                    box.error = error
                }
            }
            if box.data == nil, box.error == nil { box.error = coordination }
            done.signal()
        }
        guard done.wait(timeout: .now() + wait) == .success else {
            box.coordinator.cancel()
            throw first
        }
        if let data = box.data { return data }
        throw box.error ?? first
    }

    /// Runs `body` with this thread allowed to bring down a file the sync holds without its data, whatever the
    /// process was started as, and puts the thread's setting back.
    private static func materializing<T>(_ body: () throws -> T) rethrows -> T {
        let was = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
        defer { if was >= 0 { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, was) } }
        return try body()
    }

    /// The Macs to show at `now`: none older than `RemoteStatus.forgetAfter`, the ones online first, then by name.
    static func shown(_ macs: [RemoteStatus], at now: Date) -> [RemoteStatus] {
        macs.filter { now.timeIntervalSince($0.written) <= RemoteStatus.forgetAfter }
            .sorted { a, b in
                let (ao, bo) = (a.offline(at: now), b.offline(at: now))
                if ao != bo { return !ao }
                if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                return a.id < b.id
            }
    }

    static func coder() -> JSONDecoder { RemoteStatus.coder().1 }

    static func requestDownload(_ url: URL, placeholder: URL?) {
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            if let placeholder { try? FileManager.default.startDownloadingUbiquitousItem(at: placeholder) }
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "no \"\(key.stringValue)\""
        case DecodingError.typeMismatch(_, let ctx), DecodingError.valueNotFound(_, let ctx):
            ctx.codingPath.map(\.stringValue).joined(separator: ".") + ": " + ctx.debugDescription
        case DecodingError.dataCorrupted: "not JSON"
        default: error.localizedDescription
        }
    }

    /// This Mac's machine id as deskdash keeps it (`<state>/machine-id`), without making one: for the app, which only
    /// reads. `DESKDASH_STATE` moves the state folder (for trying things on scratch folders).
    static func ownID() -> String? {
        let path = stateFolder + "/machine-id"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    /// deskdash's state folder: `~/.local/state/deskdash`, or `DESKDASH_STATE` when set.
    static var stateFolder: String {
        if let dir = ProcessInfo.processInfo.environment["DESKDASH_STATE"], !dir.isEmpty {
            return (dir as NSString).expandingTildeInPath
        }
        return WidgetFeed.home + "/.local/state/deskdash"
    }

    /// A path from the config, with `~` as the real home folder.
    static func expand(_ path: String) -> String {
        path.hasPrefix("~") ? WidgetFeed.home + path.dropFirst() : path
    }

    #if os(macOS)
    /// Lets this whole process bring down iCloud folders and files that macOS has evicted to save space ("dataless").
    /// A background job (the feeder's ProcessType Background) may start with that off: then any lstat, write or listing
    /// inside an evicted folder fails with EDEADLK (11) until something else touches the folder. That kept the iPhone's
    /// folder without this Mac's report and the relayed ones for days (2026-12-17 to 12-20). Call it before reading or
    /// writing a shared folder: two system calls when it is already on.
    static func allowEvictedFiles() {
        guard !allowsEvictedFiles else { return }
        if setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                          IOPOL_MATERIALIZE_DATALESS_FILES_ON) != 0 {
            FileHandle.standardError.write(Data("share: could not allow evicted iCloud files (errno \(errno))\n".utf8))
        }
    }

    /// Whether this process may bring down evicted iCloud items (`allowEvictedFiles`).
    static var allowsEvictedFiles: Bool {
        getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS) == IOPOL_MATERIALIZE_DATALESS_FILES_ON
    }

    /// A suffix is not proof that another app's container belongs to this release.
    static var phoneFolder: URL? {
        let bundle = Bundle.main
        let identifier = bundle.object(forInfoDictionaryKey: "DeskdashPhoneBundleID") as? String
        let standalone = !["app", "appex"].contains(bundle.bundleURL.pathExtension)
        let explicit = standalone ? ProcessInfo.processInfo.environment["DESKDASH_PHONE_BUNDLE_ID"] : nil
        guard let id = identifier ?? explicit else { return nil }
        let root = URL(fileURLWithPath: WidgetFeed.home + "/Library/Mobile Documents", isDirectory: true)
        return phoneFolder(in: root, bundleID: id)
    }

    static func phoneFolder(in root: URL, bundleID: String) -> URL? {
        let parts = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.last == "deskdash", parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 }
        }) else { return nil }
        let container = root.appendingPathComponent("iCloud~" + parts.joined(separator: "~"), isDirectory: true)
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        for directory in [root, container, documents] {
            guard let values = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  values.isSymbolicLink == false, values.isDirectory == true else { return nil }
        }
        return documents
    }

    /// The folder the Macs page reads: `share.folder`, or the iPhone app's folder while that is "".
    static func shared(_ setting: String) -> String { setting.isEmpty ? phoneFolder?.path ?? "" : setting }

    /// Ask iCloud to materialize an evicted folder and its existing status before the next pass.
    static func publishReport(_ data: Data, to url: URL) throws {
        try validateFile(url)
        try data.write(to: url, options: .atomic)
    }

    /// Never create a replacement folder or publish a delayed copy over a newer report.
    static func prepareForRetry(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard (try? validateFile(url)) != nil else { return }
            guard fm.isUbiquitousItem(at: folder) || fm.isUbiquitousItem(at: url) else { return }
            requestDownload(folder, placeholder: nil)
            _ = try? fm.contentsOfDirectory(atPath: folder.path)
            if fm.fileExists(atPath: url.path) { requestDownload(url, placeholder: nil) }
        }
    }

    /// The two scans can be separated by an iCloud wait. Recheck both canonical
    /// files under coordination so an old snapshot cannot restore removed fields
    /// or displace a direct report which arrived during the wait.
    private static func relayCurrent(_ candidate: RemoteStatus, from source: URL, to target: URL,
                                     hadTarget: Bool, status: DownloadStatus) throws -> Bool {
        try validateFile(source)
        try validateFile(target)
        func ready(_ url: URL, allowMissing: Bool) throws -> Bool {
            var probe = url
            probe.removeAllCachedResourceValues()
            var info = stat()
            let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
            guard lstat(placeholder.path, &info) != 0, errno == ENOENT else { return false }
            if lstat(url.path, &info) != 0 { return allowMissing && errno == ENOENT }
            try validateRegular(info)
            let values = try probe.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            return status(probe, values).map { $0 == .current } ?? true
        }
        var coordination: NSError?
        var result: Result<Bool, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [],
            writingItemAt: target, options: [], error: &coordination) { from, to in
            result = Result {
                guard !Task.isCancelled, from.standardizedFileURL.path == source.standardizedFileURL.path,
                      to.standardizedFileURL.path == target.standardizedFileURL.path,
                      try ready(from, allowMissing: false), try ready(to, allowMissing: !hadTarget) else { return false }
                let decoder = coder()
                var current = try decoder.decode(RemoteStatus.self, from: boundedData(from))
                if current.id.isEmpty { current.id = candidate.id }
                current.observedAt = candidate.observedAt
                guard current == candidate else { return false }
                do {
                    let existing = try decoder.decode(RemoteStatus.self, from: boundedData(to))
                    guard existing.id.isEmpty || existing.id == current.id,
                          existing.written < current.written else { return false }
                } catch CocoaError.fileReadNoSuchFile {
                    guard !hadTarget else { return false }
                }
                let data = try current.encodedReport(delivery: .relayed)
                guard !Task.isCancelled else { return false }
                try publishReport(data, to: to)
                return true
            }
        }
        if let coordination { throw coordination }
        return try result?.get() ?? false
    }

    /// Copies the other Macs' statuses from `source` (`share.folder`) into `phone` (`phoneFolder`) where the copy there
    /// is older or missing: a Mac on an older deskdash writes only into `share.folder`, and an iPhone that has its own
    /// folder no longer reads that one (its bookmark stops resolving once the app has iCloud). Leaves alone a file the
    /// iPhone's folder has but this Mac cannot read yet (still coming from iCloud), which may be newer. Returns the ids
    /// copied. Reads small files: off the main thread.
    @discardableResult
    static func relay(from source: URL, to phone: URL, ownID: String, now: Date? = nil,
                      status: DownloadStatus = { _, values in values?.ubiquitousItemDownloadingStatus }) -> [String] {
        guard !Task.isCancelled else { return [] }
        let there = scan(source, ownID: ownID, download: true, now: now, status: status)
        guard !Task.isCancelled, there.listed, !there.macs.isEmpty else { return [] }
        let here = scan(phone, ownID: ownID, download: true, now: now, status: status)
        guard !Task.isCancelled, here.listed else { return [] }
        let written = Dictionary(here.macs.map { ($0.id, $0.written) }, uniquingKeysWith: { max($0, $1) })
        let unsure = Set(here.downloading).union(here.problems.keys)
        var copied: [String] = []
        for mac in there.macs.sorted(by: { $0.id < $1.id }) {
            let name = fileName(mac.id)
            guard !unsure.contains(name), !unsure.contains("." + name + ".icloud"),
                  mac.written > written[mac.id] ?? .distantPast else { continue }
            let url = phone.appendingPathComponent(name)
            do {
                // Permission or the source folder can change while waiting on iCloud.
                guard !Task.isCancelled else { break }
                if try relayCurrent(mac, from: source.appendingPathComponent(name), to: url,
                                    hadTarget: written[mac.id] != nil, status: status) {
                    copied.append(mac.id)
                }
            } catch {
                prepareForRetry(url)
                NSLog("deskdash: relay write failed code=\((error as NSError).code); retrying next pass")
            }
        }
        return copied
    }
    #endif
}

/// Briefly retry a transient iCloud failure. Bound repeated work on a permanently
/// unreadable file. Deadlines start at completion so a slow read cannot spin.
struct ReportRetry {
    private var failures = 0
    private var finished: Date?

    mutating func record(pending: Bool, at now: Date) {
        failures = pending ? min(failures + 1, 6) : 0
        finished = now
    }

    func due(at now: Date, normal: TimeInterval) -> Bool {
        guard let finished, now >= finished else { return true }
        let interval = failures == 0 ? normal : min(normal, Double(3 << (failures - 1)))
        return now.timeIntervalSince(finished) >= interval
    }
}

/// Local generation for a chosen-folder change. Never put a bookmark or a path in the cache.
struct PhoneReportScope: Codable, Equatable, Sendable {
    let generation: Data
    let demo: Bool

    func accepts(_ stored: Self?) -> Bool { !demo && stored == self }

    /// Reconcile reads finished out of order by the app, background task and widget.
    func reports(_ incoming: [RemoteStatus], cached: [RemoteStatus], from source: Self?, at now: Date) -> [RemoteStatus] {
        var latest = [String: RemoteStatus]()
        for mac in (accepts(source) ? cached : []) + incoming
        where mac.plausible(at: now) && now.timeIntervalSince(mac.written) < RemoteStatus.forgetAfter {
            latest[mac.id] = mac.combined(with: latest[mac.id], at: now)
        }
        return latest.values.sorted { $0.id < $1.id }
    }
}

/// Widget links only select an existing device. They never name a file to open.
struct DeviceLink: Identifiable, Equatable, Sendable {
    let id: String

    init(_ id: String) { self.id = id }

    static var scheme: String {
        #if os(iOS)
        "deskdash-phone"
        #else
        "deskdash-widgets"
        #endif
    }

    var url: URL { url(scheme: Self.scheme) }

    fileprivate func url(scheme: String) -> URL {
        var link = URLComponents()
        link.scheme = scheme
        link.host = "device"
        link.queryItems = [URLQueryItem(name: "id", value: id)]
        return link.url!
    }

    init?(url: URL) { self.init(url: url, scheme: Self.scheme) }

    fileprivate init?(url: URL, scheme: String) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == scheme, c.host == "device", c.path.isEmpty,
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil,
              let items = c.queryItems, items.count == 1, items[0].name == "id",
              let id = items[0].value, (1...128).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        self.id = id
    }
}

/// Only public widget destinations are addressable. Reminder details stay in the app.
enum PhoneRoute: Equatable, Sendable {
    case agents, overview, device(String)

    private static let scheme = "deskdash-phone"

    var url: URL {
        switch self {
        case .agents: URL(string: Self.scheme + "://agents")!
        case .overview: URL(string: Self.scheme + "://overview")!
        case .device(let id): DeviceLink(id).url(scheme: Self.scheme)
        }
    }

    init?(url: URL) {
        if let link = DeviceLink(url: url, scheme: Self.scheme) { self = .device(link.id) }
        else if url.absoluteString == Self.agents.url.absoluteString { self = .agents }
        else if url.absoluteString == Self.overview.url.absoluteString { self = .overview }
        else { return nil }
    }
}

/// Use pressure for memory health. A high cache occupancy alone does not mean memory is scarce.
enum ReportSignal: Equatable {
    case unknown, normal, elevated, high

    static func load(_ fraction: Double?) -> Self {
        guard let fraction, fraction.isFinite, (0...1).contains(fraction) else { return .unknown }
        return fraction >= 0.85 ? .high : fraction >= 0.60 ? .elevated : .normal
    }

    static func memory(_ pressure: Int) -> Self {
        switch pressure {
        case 1: .normal
        case 2: .elevated
        case 4: .high
        default: .unknown
        }
    }
}

extension WidgetFeed.System {
    var reportedMemory: Double? { memoryTotal > 0 ? memory : nil }
    var memorySignal: ReportSignal { reportedMemory == nil ? .unknown : .memory(pressure) }
}

/// Only aggregated signals reach accessory views. A missing activity field cannot confirm zero tasks.
struct ReportSummary: Equatable, Sendable {
    var recent = 0
    var stale = 0
    /// Stale Macs whose last report had work under way or waiting, or no activity field at all: what they are doing
    /// now is unknown. One that last reported nothing running (asleep, shut down) leaves nothing out of the total.
    var staleWithWork = 0
    var waiting = 0
    var reportingActivity = 0

    private var uncertain = false
    enum ActivityCoverage { case unavailable, partial, complete }

    /// Include stale visible Macs when deciding if a fleet total is known.
    var activityCoverage: ActivityCoverage {
        guard reportingActivity > 0 else { return .unavailable }
        return !uncertain && staleWithWork == 0 && reportingActivity == recent ? .complete : .partial
    }

    init(_ visible: [RemoteStatus], at now: Date) {
        for mac in visible {
            guard !mac.offline(at: now) else {
                stale += 1
                if let last = mac.reportedActivity, last.working == 0, last.waiting == 0, !last.uncertain {} else { staleWithWork += 1 }
                continue
            }
            recent += 1
            guard let activity = mac.reportedActivity else { continue }
            let count = activity.waiting
            if activity.uncertain { uncertain = true }
            reportingActivity += 1
            waiting += min(Int.max - waiting, count)
        }
    }
}

/// A change in the fields being shared should redraw widgets without waiting
/// for a routine measurement refresh. This comparison stays in memory.
struct WidgetReportPresence: Equatable {
    let id: String
    let name: String
    let stale: Bool
    let delayed, uncertain, working: Bool
    let waiting: Int?
    let system, battery, usage, sessions, models: Bool
    let meters: Set<String>

    init(_ mac: RemoteStatus, at now: Date, exactWaiting: Bool) {
        id = mac.id
        name = mac.name
        stale = mac.offline(at: now)
        delayed = mac.reportDelayed(at: now)
        let activity = mac.reportedActivity
        uncertain = activity?.uncertain == true
        working = (activity?.working ?? 0) > 0
        waiting = activity.map { exactWaiting ? $0.waiting : min(1, $0.waiting) }
        system = mac.system != nil
        battery = mac.battery != nil
        usage = mac.tokens != nil
        sessions = mac.sessions != nil
        models = mac.models != nil
        meters = Set(mac.meters?.all.map(\.id) ?? [])
    }
}

/// Build the timeline payload before handing an entry to WidgetKit. Accessory
/// entries have no place for a device identifier, session title or meter.
enum PhoneWidgetContent: Sendable {
    enum Surface: Sendable { case accessory, small, medium, large }
    case accessory(ReportSummary)
    case home(macs: [RemoteStatus], waiting: Int, meter: Meter?)

    init(visible: [RemoteStatus], at now: Date, surface: Surface) {
        let summary = ReportSummary(visible, at: now)
        if surface == .accessory {
            self = .accessory(summary)
            return
        }
        let waitingOnly = surface == .small && summary.waiting > 0
        let limit = surface == .large ? 4 : surface == .medium ? 3 : waitingOnly ? 2 : 1
        let selected = waitingOnly ? visible.filter {
            !$0.offline(at: now) && ($0.reportedActivity?.waiting ?? 0) > 0
        } : visible
        let macs = selected.prefix(limit).map { mac in
            var row = RemoteStatus(id: mac.id, name: mac.name, written: mac.written, every: mac.every)
            guard !waitingOnly, !mac.offline(at: now) else { return row }
            if let a = mac.reportedActivity {
                row.agents = .init(waiting: a.waiting, working: surface == .small ? a.working : 0)
            }
            if let b = mac.battery {
                row.battery = .init(level: b.level, charging: false, onPower: b.onPower, minutesLeft: nil, lowPower: false)
            }
            if let s = mac.system {
                row.system = .init(cpu: s.cpu, cores: 0, load: 0, temperature: surface == .small ? s.temperature : nil,
                                   thermal: 0, memoryUsed: s.memory, memoryTotal: s.memoryTotal > 0 ? 1 : 0,
                                   pressure: s.pressure, swapUsed: 0, volumes: [], cpuHistory: [],
                                   memoryHistory: [], temperatureHistory: [], top: [])
            }
            return row
        }
        var meter: Meter?
        if surface == .large && summary.waiting == 0 {
            meter = RemoteStatus.merge([], visible, now: now).min {
                $0.reading(at: now).tightness < $1.reading(at: now).tightness
            }
            meter?.id = "widget"
            meter?.planBelowAlert = nil
            meter?.source = nil
            meter?.reportedBy = nil
            meter?.plan = nil
            meter?.group = nil
        }
        self = .home(macs: macs, waiting: summary.waiting, meter: meter)
    }
}

/// The tokens of every Mac together (`PhoneSnapshot.tokens`).
struct TokenTotals: Equatable {
    struct Mac: Equatable {
        var name: String
        var today: Int
        var week: Int
    }

    var today = 0
    var week = 0
    var byAgent: [String: Int] = [:]
    var weekByAgent: [String: Int] = [:]
    var macs: [Mac] = []
    var excluded = 0
    var legacy = 0

    init(_ visible: [RemoteStatus], at now: Date) {
        for mac in visible {
            guard let tokens = mac.currentTokens(at: now),
                  tokens.week <= Int.max - self.week else { self.excluded += 1; continue }
            if tokens.dayStart == nil { self.legacy += 1 }
            guard tokens.week > 0 else { continue }
            let today = tokens.today
            self.today += today
            self.week += tokens.week
            if today > 0 { for (agent, n) in tokens.byAgent { self.byAgent[agent, default: 0] += n } }
            for (agent, n) in tokens.weekByAgent { self.weekByAgent[agent, default: 0] += n }
            self.macs.append(.init(name: mac.name, today: today, week: tokens.week))
        }
        self.macs.sort { ($0.today, $0.week) > ($1.today, $1.week) }
    }

    /// The agents to show, Claude and Codex first, then the others by name; only those with any.
    func agents(week: Bool) -> [(agent: String, tokens: Int)] {
        let counts = week ? weekByAgent : byAgent
        var rows: [(agent: String, tokens: Int)] = []
        var remainder = week ? self.week : today
        for key in ["claude", "codex"] + counts.keys.sorted().filter({ $0 != "claude" && $0 != "codex" }) {
            guard !key.isEmpty, let value = counts[key], value > 0, value <= remainder else { continue }
            rows.append((key, value))
            remainder -= value
        }
        // An empty key is reserved for the part of the total with no tool-level evidence.
        if remainder > 0 { rows.append(("", remainder)) }
        return rows
    }
}

/// Names are optional. Never expand a count into invented sessions or use report time as wait time.
struct ReportedWork {
    let mac: String
    let state: String
    let count: Int
    let detail: WidgetFeed.Session?
    let reported: Date

    static func rows(_ visible: [RemoteStatus], at now: Date) -> [Self] {
        var rows: [Self] = []
        for mac in visible where !mac.offline(at: now) {
            guard let a = mac.reportedActivity else { continue }
            let counts = a.counts
            let keys = Set(counts.map { $0.0 })
            let details = Dictionary(grouping: mac.sessions ?? []) { session in
                keys.contains(session.state) ? session.state : "unknown"
            }
            for (state, count) in counts where count > 0 {
                let candidates = details[state] ?? []
                // Never pick arbitrary titles when the details contradict the total.
                var missing = count
                if candidates.count <= count {
                    for var session in candidates where session.since <= mac.written {
                        if !WidgetFeed.Session.states.contains(session.state) { session.state = "unknown" }
                        rows.append(Self(mac: mac.name, state: session.state, count: 1, detail: session, reported: mac.written))
                        missing -= 1
                    }
                }
                if missing > 0 {
                    rows.append(Self(mac: mac.name, state: state, count: missing, detail: nil, reported: mac.written))
                }
            }
        }
        return rows.sorted { a, b in
            let order = WidgetFeed.Session.states
            if a.state != b.state {
                return (order.firstIndex(of: a.state) ?? order.count) < (order.firstIndex(of: b.state) ?? order.count)
            }
            if let left = a.detail, let right = b.detail { return WidgetFeed.Session.comesFirst(left, right) }
            if a.detail != nil || b.detail != nil { return a.detail != nil }
            if a.count != b.count { return a.count > b.count }
            return a.mac < b.mac
        }
    }

    static func total(_ rows: [Self]) -> Int {
        rows.reduce(0) { $0 + min(Int.max - $0, $1.count) }
    }
}

/// Local-only, per-device waiting evidence. A missing file, rename or relay replay is not a new wait.
struct WaitingTracker {
    private struct Sample {
        let written: Date
        let count: Int
        let starts: Set<Date>?
    }
    private var seen: [String: Sample] = [:]
    // A report can advance the source clock even when its activity is private
    // or unavailable. Keep the last measured count separate for deduplication.
    private var latestReport: [String: Date] = [:]
    private var started = false
    private(set) var triggeredIDs: Set<String> = []

    mutating func observe(_ visible: [RemoteStatus], at now: Date) -> Bool {
        seen = seen.filter { $0.value.written <= now + 120 && now.timeIntervalSince($0.value.written) < RemoteStatus.forgetAfter }
        latestReport = latestReport.filter { $0.value <= now + 120 && now.timeIntervalSince($0.value) < RemoteStatus.forgetAfter }
        triggeredIDs.removeAll()
        for mac in visible where !mac.offline(at: now) {
            if let latest = latestReport[mac.id], latest >= mac.written { continue }
            latestReport[mac.id] = mac.written
            let starts = mac.sessions?.filter { $0.state == "waiting" && $0.since <= mac.written }.map(\.since)
            guard let count = mac.reportedActivity?.waiting, count >= 0 else { continue }
            // An incomplete zero is not proof that the previous wait was answered.
            if count == 0 && mac.reportedActivity?.uncertain == true { continue }
            let before = seen[mac.id]
            let dates = starts.flatMap { $0.count == count ? Set($0) : nil }
            if started && count > 0 {
                if count > (before?.count ?? 0) { triggeredIDs.insert(mac.id) }
                if let previous = before?.starts, let dates, !dates.isSubset(of: previous) { triggeredIDs.insert(mac.id) }
            }
            seen[mac.id] = Sample(written: mac.written, count: count, starts: dates)
        }
        started = true
        return !triggeredIDs.isEmpty
    }
}
